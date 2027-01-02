import Foundation

/// JITKit (JITKit/ in this repo): `libblockintouch_jit.dylib`, over jkcoxson/idevice (MIT).
/// One blocking call does the whole flow; see JITKit/include/bit_jit.h.
struct JITKit: @unchecked Sendable {
    typealias LogFn = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?) -> Void
    typealias Run = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<UInt8>?, Int, LogFn?, UnsafeMutableRawPointer?)
        -> UnsafeMutablePointer<CChar>?
    typealias Free = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    struct Config: Encodable {
        var host = JITService.loopbackHost
        var rp_port: UInt16 = 49152
        var pid: UInt32 = 0
        var ddi_dir: String?
        var ddi_cryptex = false
        var timeout_secs: UInt64 = 12
        var label = "Blockintouch"
    }

    struct Outcome: Decodable, Sendable {
        var ok: Bool
        var stage: String
        var message: String
        var mode: String?
        var debug_service: Bool?
        var mounted_ddi: Bool?
        var attach_reply: String?
    }

    let runFunction: Run
    let free: Free

    /// On-device pairing (bit_jit_pair_*), used by PairingHost.
    struct Pairing: @unchecked Sendable {
        typealias EventFn = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<UInt8>?, Int) -> Void
        typealias Start = @convention(c) (UnsafePointer<CChar>?, EventFn?, UnsafeMutableRawPointer?) -> OpaquePointer?
        typealias Release = @convention(c) (OpaquePointer?) -> Void

        let start: Start
        /// Stops the pairing and waits for it; nothing calls back afterwards.
        let free: Release

        static func load() -> Pairing? {
            guard let handle = dlopen(JITKit.path, RTLD_NOW | RTLD_LOCAL),
                  let start = dlsym(handle, "bit_jit_pair_start"), let free = dlsym(handle, "bit_jit_pair_free")
            else { return nil }
            return Pairing(start: unsafeBitCast(start, to: Start.self), free: unsafeBitCast(free, to: Release.self))
        }
    }

    static var path: String {
        (Bundle.main.privateFrameworksPath ?? Bundle.main.bundlePath + "/Frameworks") + "/libblockintouch_jit.dylib"
    }
    static var included: Bool { FileManager.default.fileExists(atPath: path) }

    static func load() throws -> JITKit {
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "it isn't in this build"
            throw BlockintouchError.message("The JIT enabler couldn't be loaded (\(reason)). Update Blockintouch.")
        }
        guard let run = dlsym(handle, "bit_jit_run"), let free = dlsym(handle, "bit_jit_free") else {
            throw BlockintouchError.message("This build's JIT enabler is too old. Update Blockintouch.")
        }
        return JITKit(runFunction: unsafeBitCast(run, to: Run.self), free: unsafeBitCast(free, to: Free.self))
    }

    /// Blocks: call off the main thread. The pairing file is passed as bytes and never logged.
    func run(_ config: Config, pairing: Data) -> Outcome {
        let json = (try? String(decoding: JSONEncoder().encode(config), as: UTF8.self)) ?? "{}"
        let log: LogFn = { _, level, message in
            guard let message else { return }
            let text = String(cString: message)
            switch level {
            case 2: Log.error(.jit, text)
            case 0: Log.debug(.jit, text)
            default: Log.info(.jit, text)
            }
        }
        let result = json.withCString { cfg in
            pairing.withUnsafeBytes { bytes in
                runFunction(cfg, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, log, nil)
            }
        }
        guard let result else {
            return Outcome(ok: false, stage: "internal", message: "No answer from the JIT enabler.")
        }
        defer { free(result) }
        let data = Data(String(cString: result).utf8)
        return (try? JSONDecoder().decode(Outcome.self, from: data))
            ?? Outcome(ok: false, stage: "internal", message: "The JIT enabler's answer couldn't be read.")
    }
}
