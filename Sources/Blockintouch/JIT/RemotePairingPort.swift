import Foundation
import Network

/// Finds this iPad's RemotePairing port (`_remotepairing._tcp`, preferring the loopback
/// interface), as StikDebug does. Falls back to 49152. Needs Local Network access.
final class RemotePairingPort: @unchecked Sendable {
    static let fallback: UInt16 = 49152

    private let queue = DispatchQueue(label: "com.blockintouch.jit.bonjour")
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var selectedLoopback = false
    private var finished = false
    private var port: UInt16?
    private var continuation: CheckedContinuation<UInt16, Never>?

    static func resolve(timeout: TimeInterval = 4) async -> UInt16 {
        let worker = RemotePairingPort()
        return await withCheckedContinuation { continuation in
            worker.queue.async {
                worker.continuation = continuation
                worker.start()
                worker.queue.asyncAfter(deadline: .now() + timeout) { worker.finish() }
            }
        }
    }

    private func start() {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: parameters)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, !self.finished else { return }
            let candidates = results.compactMap { result -> (NWEndpoint, Bool)? in
                guard case .service = result.endpoint else { return nil }
                return (result.endpoint, result.interfaces.contains { $0.name.hasPrefix("lo") })
            }
            guard let pick = candidates.first(where: { $0.1 }) ?? candidates.first,
                  self.connection == nil || (!self.selectedLoopback && pick.1) else { return }
            self.selectedLoopback = pick.1
            self.connection?.cancel()
            let connection = NWConnection(to: pick.0, using: parameters)
            self.connection = connection
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.connection === connection, !self.finished else { return }
                switch state {
                case .ready, .waiting: self.record(connection)
                case .failed: self.finish()
                default: break
                }
            }
            connection.start(queue: self.queue)
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
        }
        browser.start(queue: queue)
    }

    private func record(_ connection: NWConnection) {
        guard case .hostPort(_, let port) = connection.currentPath?.remoteEndpoint, port.rawValue != 0 else { return }
        self.port = port.rawValue
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        browser?.cancel()
        connection?.cancel()
        let value = port ?? Self.fallback
        Log.info(.jit, "RemotePairing port \(value) (\(port == nil ? "fallback" : "Bonjour"))")
        continuation?.resume(returning: value)
        continuation = nil
    }
}
