// What iOS itself knows about the last crash. Java and the engines can be stopped without a word in
// their own logs (memory, a refused code page, an abort in native code): iOS hands the reason over at
// the next start, and it goes into blockintouch.log. Nothing is sent anywhere.

import Darwin
import Foundation
import MetricKit

final class SystemCrashReports: NSObject, MXMetricManagerSubscriber {
    static let shared = SystemCrashReports()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {}

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] { write(crash) }
            for hang in payload.hangDiagnostics ?? [] {
                Log.notice(.launcher, "iOS saw the app hang for \(hang.hangDuration.formatted())")
            }
        }
    }

    private func write(_ crash: MXCrashDiagnostic) {
        func text(_ value: NSNumber?) -> String { value.map { String(describing: $0) } ?? "–" }
        Log.error(.launcher, "iOS crash report: exception \(text(crash.exceptionType)), code \(text(crash.exceptionCode)), signal \(text(crash.signal)), "
                  + "app \(crash.applicationVersion) (\(crash.metaData.applicationBuildVersion)), \(crash.metaData.osVersion)")
        if let reason = crash.terminationReason { Log.error(.launcher, "iOS’s reason: " + reason) }
        if let region = crash.virtualMemoryRegionInfo { Log.notice(.launcher, "Memory there: " + region) }
        for frame in Self.frames(crash.callStackTree.jsonRepresentation()) { Log.notice(.launcher, "  " + frame) }
    }

    /// The crashed thread, innermost first: "libjvm.dylib + 123456".
    static func frames(_ json: Data, limit: Int = 30) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let stacks = root["callStacks"] as? [[String: Any]] else { return [] }
        let stack = stacks.first { $0["threadAttributed"] as? Bool == true } ?? stacks.first
        var found: [String] = []
        var next = (stack?["callStackRootFrames"] as? [[String: Any]])?.first
        while let frame = next, found.count < limit {
            let name = frame["binaryName"] as? String ?? "?"
            let offset = (frame["offsetIntoBinaryTextSegment"] as? NSNumber)?.uint64Value ?? 0
            found.append("\(name) + \(offset)")
            next = (frame["subFrames"] as? [[String: Any]])?.first
        }
        return found
    }
}

/// The app's memory now, and how much more iOS lets it have.
enum MemoryNow {
    private static let available: (@convention(c) () -> Int)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "os_proc_available_memory") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Int).self)
    }()

    static var text: String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let used = result == KERN_SUCCESS ? "\(info.phys_footprint >> 20) MB used" : "memory unknown"
        return used + (available.map { ", \($0() >> 20) MB left" } ?? "")
    }
}
