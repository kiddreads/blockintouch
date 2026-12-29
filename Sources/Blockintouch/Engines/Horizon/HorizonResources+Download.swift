import Foundation

/// On-device download and preparation of Horizon's game files (HorizonPreparer): Mojang's files
/// straight from Mojang, the computed tables from the facts release, assembled by PrepareKit.
extension HorizonResources {
    /// Roughly what the download takes, shown before it starts and checked against free space.
    nonisolated static let estimatedDownloadBytes: Int64 = 530_000_000

    /// Downloads (resuming what an earlier try left) and prepares Minecraft into its folder.
    func download(progress: @escaping (TaskProgress) -> Void) async throws {
        guard PrepareKit.included else {
            throw BlockintouchError.message(
                "This build can’t prepare Minecraft on the device (no preparer inside). Install the latest Blockintouch, "
                + "or import ready Horizon resources in Horizon Setup.")
        }
        let destination = folder(for: Self.minecraftVersion)
        try await HorizonPreparer().prepare(into: destination, progress: progress)
        load()
    }

    /// What a download would fetch now (for the confirm sheet). Nil when Mojang can't be reached.
    nonisolated static func downloadPlan() async -> HorizonPreparer.Plan? {
        try? await HorizonPreparer().plan()
    }
}
