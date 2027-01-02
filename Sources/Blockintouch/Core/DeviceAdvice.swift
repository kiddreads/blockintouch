import Foundation

/// Blockintouch runs on every iPhone and iPad with iOS 17 or later and never refuses one. This says
/// when a device is below what we recommend: 3 GB of memory, and an iPhone 15 or an iPad as fast
/// (A16, A17 Pro or M1 and later).
enum DeviceAdvice {
    /// A "3 GB" device reports a little less than that.
    static let recommendedMemory: UInt64 = 2_700_000_000

    /// Why the device isn't recommended, or nil when it is.
    static func warning(model: String, memory: UInt64) -> String? {
        var reasons: [String] = []
        if memory < recommendedMemory { reasons.append("it has less than 3 GB of memory") }
        if isOlder(model) { reasons.append("its chip is older than the iPhone 15’s") }
        guard !reasons.isEmpty else { return nil }
        return "You can still try everything, but we don’t recommend this device: " + reasons.joined(separator: " and ")
            + ". Minecraft may be slow, or close by itself when memory runs out. "
            + "Bedrock, older Java versions and a low render distance work best."
    }

    /// Whether `model` ("iPhone15,4") has a chip older than A16. One we don't know counts as new.
    static func isOlder(_ model: String) -> Bool {
        guard let match = model.wholeMatch(of: #/(iPhone|iPad)(\d+),(\d+)/#),
              let major = Int(match.2), let minor = Int(match.3) else { return false }
        if match.1 == "iPhone" {
            return major < 15 // iPhone15,2 and 15,3 (14 Pro) have the iPhone 15's chip
        }
        switch major {
        case ..<13: return true
        case 13: return !((4...11).contains(minor) || (16...17).contains(minor)) // iPad Pro and Air with M1
        case 14: return minor < 3 // iPad mini 6; the rest have M2
        default: return false
        }
    }
}

@MainActor
extension DeviceAdvice {
    static let current: String? = warning(model: JITService.hardware, memory: ProcessInfo.processInfo.physicalMemory)
}
