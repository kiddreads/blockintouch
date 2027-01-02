import Foundation
import UIKit

/// Blockintouch's built-in JIT enabler: Blockintouch asks the iPad's own debugserver (through
/// LocalDevVPN) to attach to it and detach, which marks the process CS_DEBUGGED. Chips without
/// TXM (A12Z, and every chip before iPadOS 26) can then run code they write themselves (on
/// iPadOS 26 and later through two views of the same pages, see JITCodeMemory.c).
/// Keeping a debugger attached is another process's job: at each of its stops the whole app is
/// frozen, so it can't answer itself. On TXM devices, and when the code memory test fails after
/// all, StikDebug stays attached and runs Amethyst's Universal JIT script.
@MainActor
final class JITService: ObservableObject {
    static let shared = JITService()
    nonisolated static let loopbackHost = "10.7.0.1"

    struct Result: Sendable {
        var date = Date()
        var ok: Bool
        var title: String
        var detail: String
        var stage: String = ""
    }

    @Published private(set) var isOn = DeviceCapabilities.jitEnabled
    @Published private(set) var memoryWorks: Bool?
    @Published private(set) var busy = false
    @Published private(set) var step: String?
    @Published private(set) var last: Result?
    @Published private(set) var pairingKind = PairingStore.kind
    /// The player asked StikDebug to keep its debugger attached for this run.
    private(set) var scriptRequested = false

    private init() { refresh() }

    // MARK: Status

    func refresh() {
        isOn = DeviceCapabilities.jitEnabled
        if !isOn || Self.debuggerAttached { memoryWorks = nil }
        pairingKind = PairingStore.kind
    }

    /// True while a debugger is attached now (an app's parent is otherwise launchd).
    nonisolated static var debuggerAttached: Bool { getppid() != 1 }

    /// Writes and runs code the way Java will (JITCodeMemory.c). nil when it can't be told: JIT is
    /// off, a debugger is attached (its script maps the memory), or the device has TXM.
    @discardableResult
    func testCodeMemory() -> Bool? {
        guard DeviceCapabilities.jitEnabled, !Self.debuggerAttached, !Self.hasTXM else {
            memoryWorks = nil
            return nil
        }
        if memoryWorks == true { return true }
        typealias Test = @convention(c) () -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2) /* RTLD_DEFAULT */, "bit_jit_code_memory") else {
            return nil
        }
        // written first: should the test end the app, the log says where
        Log.notice(.jit, "Testing code memory")
        let answer = unsafeBitCast(symbol, to: Test.self)()
        memoryWorks = answer == 0
        if answer == 0 {
            Log.notice(.jit, "Code memory works")
        } else {
            let why = ["no executable mapping", "no second view of the pages", "the view couldn't be made writable",
                       "running the code faulted", "the code gave a wrong answer"]
            Log.error(.jit, "Code memory test failed: " + ((1...why.count).contains(Int(answer)) ? why[Int(answer) - 1] : "\(answer)"))
        }
        return memoryWorks
    }

    /// How JIT stands, for the report about a Java session that ended badly.
    var state: String {
        let flag = DeviceCapabilities.jitEnabled ? "debugger flag set" : "debugger flag not set"
        let debugger = Self.debuggerAttached ? "debugger attached" + (scriptRequested ? " (StikDebug script)" : "") : "no debugger attached"
        let memory = memoryWorks.map { $0 ? "code memory works" : "code memory fails" } ?? "code memory not tested"
        return "\(flag), \(debugger), \(memory), TXM \(Self.hasTXM ? "yes" : "no"), \(Self.hardware)"
    }

    /// Right before Java starts. With StikDebug's debugger still attached on a device without TXM,
    /// Amethyst and its Java are told to ask it for their code memory, as they do on TXM devices
    /// (Amethyst's JIT_FLAGS: iOS 26, mirrored, TXM).
    func prepareJavaLaunch() {
        if scriptRequested && Self.debuggerAttached && !Self.hasTXM {
            setenv("JIT_FLAGS", "0x7", 1)
        }
        Log.notice(.jit, "Starting Java with: " + state)
    }

    /// Engines that need JIT: Java while it runs inside Blockintouch, except Geode set to play
    /// without it and a version that can.
    static func wants(_ profile: GameProfile) -> Bool {
        switch profile.engine {
        case .geode: !(GeodeSettings.shared.withoutJIT && GeodeSettings.canPlayWithoutJIT(profile.version))
        case .amethyst: EmbeddedJava.active
        // Flame is its own app and turns its own JIT on
        case .bedrockIPA, .horizon, .flame, .web: false
        }
    }

    static var hardware: String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
    }

    /// Whether this device has TXM, where attach-and-detach no longer gives JIT (StikDebug's rule:
    /// iPadOS 27 everywhere but iPad8,11/12; iPadOS 26 on A15/M2 and later).
    static var hasTXM: Bool {
        let model = hardware
        if #available(iOS 27.0, *) { return model != "iPad8,11" && model != "iPad8,12" }
        if #available(iOS 26.0, *) {
            guard let match = model.firstMatch(of: #/(iPhone|iPad)(\d+),(\d+)/#),
                  let major = Double(match.2), let minor = Double(match.3) else { return false }
            let version = major + minor / pow(10, Double(String(Int(minor)).count))
            return version >= (match.1 == "iPad" ? 14.5 : 14.2)
        }
        return false
    }

    var canTryBuiltIn: Bool { JITKit.included && !Self.hasTXM }

    // MARK: Enable

    /// Turns JIT on with the built-in enabler. Returns true when it is on afterwards.
    @discardableResult
    func enable(progress: ((String) -> Void)? = nil) async -> Bool {
        refresh()
        if isOn {
            finish(onResult(detail: "Already on."))
            return true
        }
        guard !busy else { return false }
        if Self.hasTXM {
            finish(Result(ok: false, title: "Needs StikDebug",
                          detail: "This device has TXM: JIT needs StikDebug and its script.", stage: "txm"))
            return false
        }
        guard JITKit.included, let kit = try? JITKit.load() else {
            finish(Result(ok: false, title: "Not in this build", detail: "This build has no JIT enabler. Update Blockintouch.", stage: "missing"))
            return false
        }
        guard let pairing = PairingStore.load() ?? PairingStore.bundled, let kind = PairingStore.kind(of: pairing) else {
            finish(Result(ok: false, title: "Add a pairing file", detail: "Pair on this iPad, or import a pairing file, in Settings → JIT.", stage: "pairing"))
            return false
        }
        busy = true
        defer { busy = false; step = nil }
        func say(_ text: String) { step = text; progress?(text) }

        say("Connecting to this iPad")
        Log.notice(.jit, "Enabling JIT (\(kind.rawValue) pairing, \(Self.hardware), iOS \(UIDevice.current.systemVersion))")
        var config = JITKit.Config()
        config.pid = UInt32(getpid())
        config.ddi_cryptex = DeveloperDiskImage.kind == .cryptex
        if kind == .remotePairing { config.rp_port = await RemotePairingPort.resolve() }
        if DeveloperDiskImage.isCached() { config.ddi_dir = DeveloperDiskImage.directory(DeveloperDiskImage.kind).path }

        var outcome = await Self.run(kit, config, pairing)
        if outcome.stage == "needs_ddi" {
            do {
                say("Downloading the developer disk image")
                let folder = try await DeveloperDiskImage.ensure { _, text in
                    Task { @MainActor in JITService.shared.step = text }
                }
                config.ddi_dir = folder.path
                say("Mounting the developer disk image")
                outcome = await Self.run(kit, config, pairing)
            } catch {
                finish(Result(ok: false, title: "Disk image didn't download", detail: error.localizedDescription, stage: "ddi"))
                return false
            }
        }
        guard outcome.ok else {
            finish(Self.explain(outcome))
            return false
        }
        // CS_DEBUGGED is set by the attach; give the kernel a moment.
        for _ in 0..<20 where !DeviceCapabilities.jitEnabled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        refresh()
        if isOn {
            finish(onResult(detail: "Turned on by Blockintouch."))
        } else {
            finish(Result(ok: false, title: "JIT didn't turn on",
                          detail: "The debugger attached but iOS didn't mark Blockintouch. Try StikDebug.", stage: "verify"))
        }
        return isOn
    }

    /// The result when the debugger flag is set: it only counts if code memory works.
    private func onResult(detail: String) -> Result {
        if testCodeMemory() == false {
            return Result(ok: false, title: "JIT is on, but code memory fails",
                          detail: "Java couldn't run like this. StikDebug can keep its debugger attached instead.", stage: "memory")
        }
        return Result(ok: true, title: "JIT is on", detail: detail)
    }

    /// Checks the connection and the debug service without attaching.
    func check() async {
        guard !busy else { return }
        guard let kit = try? JITKit.load() else {
            finish(Result(ok: false, title: "Not in this build", detail: "This build has no JIT enabler.", stage: "missing"))
            return
        }
        guard let pairing = PairingStore.load() ?? PairingStore.bundled, let kind = PairingStore.kind(of: pairing) else {
            finish(Result(ok: false, title: "Add a pairing file", detail: "Pair on this iPad, or import a pairing file, first.", stage: "pairing"))
            return
        }
        busy = true
        step = "Checking the connection"
        defer { busy = false; step = nil }
        var config = JITKit.Config()
        config.ddi_cryptex = DeveloperDiskImage.kind == .cryptex
        if kind == .remotePairing { config.rp_port = await RemotePairingPort.resolve() }
        let outcome = await Self.run(kit, config, pairing)
        if outcome.ok {
            finish(Result(ok: true, title: "Connection works", detail: "The debug service is ready."))
        } else if outcome.stage == "needs_ddi" {
            finish(Result(ok: true, title: "Connection works",
                          detail: "The developer disk image will be downloaded (about 20 MB) the first time."))
        } else {
            finish(Self.explain(outcome))
        }
    }

    private nonisolated static func run(_ kit: JITKit, _ config: JITKit.Config, _ pairing: Data) async -> JITKit.Outcome {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: kit.run(config, pairing: pairing))
            }
        }
    }

    private static func explain(_ outcome: JITKit.Outcome) -> Result {
        let pair: (String, String)
        switch outcome.stage {
        case "connect":
            pair = ("Turn on LocalDevVPN first", "Blockintouch couldn't reach this iPad. Turn on LocalDevVPN, then try again.")
        case "pairing":
            pair = ("Pairing file problem", outcome.message)
        case "pair":
            pair = ("Pairing file not accepted", "Pair again, or import a new pairing file for this iPad (a passcode change or reset makes the old one stop working).")
        case "tunnel":
            pair = ("Connection failed", "The iPad answered but the tunnel didn't open. Turn LocalDevVPN off and on, then try again.")
        case "ddi":
            pair = ("Developer disk image failed", outcome.message)
        case "debug":
            pair = ("Debugger unavailable", "Turn on Developer Mode in Settings → Privacy & Security, then try again.")
        case "attach":
            pair = ("Debugger said no", outcome.message)
        default:
            pair = ("JIT didn't turn on", outcome.message)
        }
        let (title, detail) = pair
        return Result(ok: false, title: title, detail: ["pair", "tunnel", "debug"].contains(outcome.stage) ? detail + " (" + outcome.message + ")" : detail,
                      stage: outcome.stage)
    }

    private func finish(_ result: Result) {
        last = result
        refresh()
        if result.ok { Log.notice(.jit, "\(result.title): \(result.detail)") } else { Log.error(.jit, "\(result.title): \(result.detail)") }
    }

    // MARK: Other apps

    /// Amethyst's Universal JIT script, bundled with the embedded Java engines. StikDebug
    /// runs it on TXM devices (iPadOS 26+), where the debugger has to stay attached.
    static var universalScript: Data? {
        try? Data(contentsOf: EmbeddedJava.jitScriptURL)
    }

    /// The fallback order after the built-in enabler: StikDebug (with the script on TXM devices),
    /// then SideStore. Returns false when neither app answered.
    @discardableResult
    static func requestFromOtherApp() async -> Bool {
        if await openStikDebug(script: hasTXM ? universalScript : nil) { return true }
        return await openSideStore()
    }

    /// StikDebug with Amethyst's script, so that its debugger stays attached. On devices without
    /// TXM, StikDebug only runs scripts with "Always Run Scripts" on in its settings.
    func openStikDebugToStayAttached() async -> Bool {
        guard let script = Self.universalScript else { return false }
        scriptRequested = true
        return await Self.openStikDebug(script: script)
    }

    static var stikDebugInstalled: Bool {
        DeviceCapabilities.canOpen(scheme: "stikdebug") || DeviceCapabilities.canOpen(scheme: "stikjit")
    }
    static var sideStoreInstalled: Bool { DeviceCapabilities.canOpen(scheme: "sidestore") }

    /// stikdebug://enable-jit?bundle-id=…&pid=…[&script-data=…] (StikDebug's HomeView). On TXM
    /// devices StikDebug keeps the debugger attached and runs `script` (base64 JavaScript),
    /// e.g. Amethyst's Universal JIT script.
    @discardableResult
    static func openStikDebug(script: Data? = nil) async -> Bool {
        var link = "enable-jit?bundle-id=\(Bundle.main.bundleIdentifier ?? "")&pid=\(getpid())"
        if let script {
            link += "&script-data=" + (script.base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        }
        for scheme in ["stikdebug", "stikjit"] {
            if let url = URL(string: "\(scheme)://\(link)"), await UIApplication.shared.open(url) {
                Log.info(.jit, "Asked StikDebug for JIT (script: \(script != nil))")
                return true
            }
        }
        return false
    }

    /// SideStore has no JIT link: this opens it, and the player long-presses Blockintouch in
    /// My Apps → Enable JIT.
    @discardableResult
    static func openSideStore() async -> Bool {
        guard let url = URL(string: "sidestore://") else { return false }
        return await UIApplication.shared.open(url)
    }

    /// Asks SideStore for its pairing file: sidestore://pairing?urlName=blockintouch, answered
    /// with blockintouch://pairingFile?data=<base64> (SideStore's ExportPairingFileHandler).
    @discardableResult
    static func askSideStoreForPairing() async -> Bool {
        guard let url = URL(string: "sidestore://pairing?urlName=blockintouch") else { return false }
        return await UIApplication.shared.open(url)
    }

    /// blockintouch://pairingFile?data=… Returns a message for the launcher, or nil when the URL
    /// isn't JIT's.
    func handle(_ url: URL) -> (ok: Bool, title: String, detail: String)? {
        guard url.scheme == "blockintouch", url.host?.lowercased() == "pairingfile" else { return nil }
        do {
            let kind = try PairingStore.importCallback(url)
            refresh()
            return (true, "Pairing file added", "From SideStore (\(kind.rawValue)).")
        } catch {
            return (false, "Pairing file not added", error.localizedDescription)
        }
    }

    func importPairing(_ url: URL) -> (ok: Bool, title: String, detail: String) {
        do {
            let kind = try PairingStore.importFile(url)
            refresh()
            return (true, "Pairing file added", kind.rawValue + " pairing.")
        } catch {
            return (false, "Pairing file not added", error.localizedDescription)
        }
    }

    func removePairing() {
        PairingStore.remove()
        refresh()
    }
}
