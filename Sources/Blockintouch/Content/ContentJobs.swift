// Downloads that go on while the player looks elsewhere: each has a progress bar and can be
// cancelled. One shared object, so leaving a page changes nothing.

import Combine
import Foundation

@MainActor
final class ContentJobs: ObservableObject {
    static let shared = ContentJobs()

    struct Job: Identifiable {
        var id: String
        var progress: TaskProgress
    }

    @Published private(set) var jobs: [Job] = []
    private var tasks: [String: Task<Void, Never>] = [:]

    typealias Report = @Sendable (TaskProgress) -> Void

    func contains(_ id: String) -> Bool { tasks[id] != nil }

    /// Nothing happens when `id` is already running.
    func start(_ id: String, title: String, detail: String = "",
               work: @escaping @MainActor (_ report: @escaping Report) async -> Void) {
        guard tasks[id] == nil else { return }
        jobs.append(Job(id: id, progress: TaskProgress(title: title, detail: detail)))
        tasks[id] = Task { @MainActor in
            await work { progress in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.report(id, progress) } }
            }
            tasks[id] = nil
            jobs.removeAll { $0.id == id }
        }
    }

    private func report(_ id: String, _ progress: TaskProgress) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].progress = progress
    }

    /// The work stops at its next step and cleans up after itself.
    func cancel(_ id: String) {
        tasks[id]?.cancel()
        if let index = jobs.firstIndex(where: { $0.id == id }) {
            jobs[index].progress = TaskProgress(title: "Cancelling", detail: jobs[index].progress.detail)
        }
    }
}
