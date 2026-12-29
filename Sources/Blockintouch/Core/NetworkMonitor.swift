import Foundation
import Network
import SwiftUI

/// Whether the device has a network path. Offline, Java plays singleplayer with the saved profile.
@MainActor
final class NetworkMonitor: ObservableObject {
    /// Assumed online until the first path update, which arrives right after start.
    @Published private(set) var isOnline = true
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            // Delivered on the main queue (start below).
            MainActor.assumeIsolated {
                let online = path.status != .unsatisfied
                if self?.isOnline != online { self?.isOnline = online }
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }
}
