import Foundation

/// On-device download and preparation of Horizon's game files. Placeholder until it is built.
extension HorizonResources {
    /// Roughly what the download takes, shown before it starts and checked against free space.
    nonisolated static let estimatedDownloadBytes: Int64 = 600_000_000

    func download(progress: @escaping (TaskProgress) -> Void) async throws {
        throw BlockintouchError.message("On-device download arrives in the next build.")
    }
}
