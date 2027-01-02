// Settings' "Updates" panel, and the once-a-day look at launch.

import SwiftUI
import UIKit

private enum UpdateDefaults {
    static let automatic = "updates.automatic"
    static let lastLooked = "updates.lastLooked"
}

struct UpdatePanel: View {
    @Environment(\.look) private var look
    @AppStorage(UpdateDefaults.automatic) private var automatic = true
    @State private var found: AvailableUpdate?
    @State private var message: String?
    @State private var looking = false

    var body: some View {
        LauncherPanel(title: "UPDATES") {
            if let number = AppBuild.number.flatMap(Int.init) {
                ChunkyToggle(title: "Look for new builds", detail: "Once a day, on GitHub.", isOn: $automatic)
                if let found {
                    Button { UIApplication.shared.open(found.page) } label: {
                        Label("Get build \(found.build)", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.chunky(.primary, fill: true))
                    LauncherNote("Install it over this one with SideStore: your installations and worlds stay.")
                }
                ExtrasMessage(text: message)
                Button { check(after: number) } label: { Label(looking ? "Looking…" : "Check now", systemImage: "arrow.clockwise") }
                    .buttonStyle(.chunky(.secondary, fill: true))
                    .disabled(looking)
            } else {
                LauncherNote("This build was made by hand, so it has no number to compare.")
                Button { UIApplication.shared.open(UpdateCheck.releasesPage) } label: {
                    Label("Open releases", systemImage: "arrow.up.right")
                }
                .buttonStyle(.chunky(.secondary, fill: true))
            }
        }
    }

    private func check(after number: Int) {
        looking = true
        message = nil
        Task {
            do {
                found = try await UpdateCheck.newer(than: number)
                if found == nil { message = "You have the newest build." }
            } catch {
                message = error.localizedDescription
            }
            looking = false
        }
    }
}

extension LauncherModel {
    /// Quiet unless there is something newer.
    func lookForUpdate() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: UpdateDefaults.automatic) as? Bool ?? true,
              let number = AppBuild.number.flatMap(Int.init),
              Date().timeIntervalSince1970 - defaults.double(forKey: UpdateDefaults.lastLooked) > 86_400 else { return }
        // a failed look waits for tomorrow too
        defaults.set(Date().timeIntervalSince1970, forKey: UpdateDefaults.lastLooked)
        Task {
            guard let found = try? await UpdateCheck.newer(than: number) else { return }
            inbox.post(.info, "Blockintouch build \(found.build) is out", "Get it from Settings → Updates.")
        }
    }
}
