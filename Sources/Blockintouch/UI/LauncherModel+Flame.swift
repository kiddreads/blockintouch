// Talking to the separate FlameLauncher BT app: opening it, asking for its installations, and
// what it answers when a game can't start.

import UIKit

extension LauncherModel {
    func openFlame() {
        guard let url = FlameApp.route(nil) else { return }
        send(url)
    }

    /// Flame comes to the front and comes back with its list.
    func askFlameForInstances() {
        guard let link = FlameLink.instances, let url = FlameApp.route(link) else { return }
        FlameApp.noteAskedForList()
        send(url)
    }

    private func send(_ url: URL) {
        Task {
            if await !UIApplication.shared.open(url) {
                fail("Flame didn’t open", "Open it from the Home Screen once, then try again.")
            }
        }
    }

    func handle(_ answer: FlameLink.Answer) {
        switch answer {
        case .instances(let list):
            guard FlameApp.takeAskedForList() else { return }
            FlameApp.instances = list
            revision += 1
            inbox.post(.success, "Got Flame’s installations",
                       list.isEmpty ? "Flame has none yet. Make one there first."
                                    : "Edit a Flame installation to pick one of \(list.count).")
        case .launchFailed(let reason):
            guard FlameApp.takeSentLaunch() else { return }
            flameDidNotStart(reason)
        }
    }

    private func flameDidNotStart(_ reason: String) {
        handOffFailed()
        let profile = selectedProfile(for: .java).flatMap { $0.engine == .flame ? $0 : nil }
        var message = "Flame couldn’t start the game."
        var actions = [LauncherAlert.Action(title: "Open Flame") { [weak self] in self?.openFlame() }]
        switch reason {
        case "busy":
            message = "Another game is running in Flame. Close it there first, then press Play again."
        case "not-found":
            let picked = profile?.options[FlameLink.instanceOption] != nil
            let wanted = profile.map { $0.launcherVersionText } ?? "that version"
            message = picked
                ? "The installation picked for this one isn’t in Flame any more. Pick another in its settings."
                : "Flame has no installation of \(wanted). Install it in Flame once (Flame downloads it), then press Play here again."
            if let profile {
                actions.append(.init(title: "Edit installation") { [weak self] in self?.sheet = .editor(profile, .flame) })
            }
        default:
            break
        }
        actions.append(.init(title: "Cancel"))
        log.append("Flame didn’t start the game: " + reason)
        alert = LauncherAlert(title: "Flame didn’t start it", message: message,
                              symbol: "exclamationmark.triangle.fill", actions: actions)
    }
}
