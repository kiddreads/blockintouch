import Foundation
#if canImport(UIKit)
import UIKit
#endif

@_silgen_name("csops")
private func csops(_ pid: pid_t, _ ops: UInt32, _ useraddr: UnsafeMutableRawPointer?, _ usersize: Int) -> Int32

/// Device facts the UI shows (JIT state for the classic engine, LiveContainer presence).
enum DeviceCapabilities {
    /// True while the process is being debugged (StikDebug / SideStore "Enable JIT").
    static var jitEnabled: Bool {
        var flags: UInt32 = 0
        let status = csops(getpid(), 0 /* CS_OPS_STATUS */, &flags, MemoryLayout<UInt32>.size)
        return status == 0 && flags & 0x1000_0000 /* CS_DEBUGGED */ != 0
    }

    /// The scheme must be listed in LSApplicationQueriesSchemes.
    static func canOpen(scheme: String) -> Bool {
        #if canImport(UIKit)
        guard let url = URL(string: "\(scheme)://") else { return false }
        if Thread.isMainThread {
            return MainActor.assumeIsolated { UIApplication.shared.canOpenURL(url) }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { UIApplication.shared.canOpenURL(url) }
        }
        #else
        return false
        #endif
    }
}
