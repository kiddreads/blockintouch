// The links FlameLauncher BT understands (its docs/LAUNCH-CONTRACT.md) and the answers it sends back.
// Foundation only, so it can be checked against FlameLauncher's own parser outside the app.
// Nothing about a Microsoft account ever goes into a link: Flame signs in by itself.

import Foundation

enum FlameLink {
    static let scheme = "flamelauncherbt"
    static let releasePage = "https://github.com/kiddreads/FlameLauncher/releases/tag/bt-1"
    /// Blockintouch's own scheme, for Flame's answers.
    static let returnScheme = "blockintouch"
    /// The mod loaders Flame has (no OptiFine).
    static let loaders = ["fabric", "forge", "neoforge", "quilt"]
    /// Flame's interpreter is Java 8 and 21: nothing that needs Java 25.
    static let newestInterpreted = "1.21.11"
    /// GameProfile.options: "interpreter", nothing for JIT.
    static let modeOption = "flameMode"
    /// GameProfile.options: the id of one installation in Flame; nothing for the newest played.
    static let instanceOption = "flameInstance"

    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case jit, interpreter
        var id: String { rawValue }
    }

    /// One installation as Flame lists it.
    struct Instance: Codable, Hashable, Identifiable, Sendable {
        var id: String
        var name: String
        var version: String
        /// "vanilla", "fabric", "forge", "neoforge" or "quilt".
        var loader: String
        var mode: String
    }

    enum Answer: Equatable, Sendable {
        case instances([Instance])
        case launchFailed(reason: String)
    }

    /// An installation id is used before version and loader. Without one, Flame starts the newest
    /// played installation of the version and loader: "vanilla" is said, or a modded one would do.
    static func launch(instance: String?, version: String, loader: String?, mode: Mode) -> URL? {
        var items: [(String, String)] = []
        if let instance, !instance.isEmpty {
            items.append(("instance", instance))
        } else {
            guard !version.isEmpty else { return nil }
            items.append(("version", version))
            items.append(("loader", loader ?? "vanilla"))
        }
        items.append(("mode", mode.rawValue))
        items.append(("return", returnScheme))
        return link(scheme, "launch", items)
    }

    static var instances: URL? { link(scheme, "instances", [("return", returnScheme)]) }

    static var open: URL? { link(scheme, "open", []) }

    /// Through LiveContainer, which iOS knows instead of Flame. `app` is Flame's folder there
    /// ("….app"), `data` its data folder (may be empty). Without a link Flame only opens.
    static func liveContainer(_ inner: URL?, app: String, data: String) -> URL? {
        var folder = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folder.isEmpty else { return nil }
        if !folder.lowercased().hasSuffix(".app") { folder += ".app" }
        var items = [("bundle-name", folder)]
        let container = data.trimmingCharacters(in: .whitespacesAndNewlines)
        if !container.isEmpty { items.append(("container-folder-name", container)) }
        if let inner { items.append(("open-url", Data(inner.absoluteString.utf8).base64EncodedString())) }
        return link("livecontainer", "livecontainer-launch", items)
    }

    /// Flame's answer, if this link is one. Any app can send such a link, so it is only read.
    static func answer(_ url: URL) -> Answer? {
        guard url.scheme?.lowercased() == returnScheme else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        switch url.host?.lowercased() {
        case "launch-failed":
            return .launchFailed(reason: value("reason") ?? "")
        case "instances":
            guard let text = value("list"), text.utf8.count < 500_000,
                  let list = try? JSONDecoder().decode([Instance].self, from: Data(text.utf8)) else { return nil }
            return .instances(Array(list.filter { !$0.id.isEmpty && !$0.version.isEmpty }.prefix(200)))
        default:
            return nil
        }
    }

    static func interpreterRuns(_ version: String) -> Bool {
        // weekly snapshots ("25w41a"): from 2026 on they need Java 25
        if let week = version.wholeMatch(of: #/([0-9]{2})w[0-9]{2}.*/#) { return (Int(week.1) ?? 0) < 26 }
        // old alpha and beta ("b1.7.3")
        guard version.first?.isNumber == true else { return true }
        let release = String(version.prefix { $0.isNumber || $0 == "." })
        return release.compare(newestInterpreted, options: .numeric) != .orderedDescending
    }

    /// Every value percent-encoded, as the contract asks.
    private static func link(_ scheme: String, _ host: String, _ items: [(String, String)]) -> URL? {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var text = scheme + "://" + host
        for (index, item) in items.enumerated() {
            guard let value = item.1.addingPercentEncoding(withAllowedCharacters: plain) else { return nil }
            text += (index == 0 ? "?" : "&") + item.0 + "=" + value
        }
        return URL(string: text)
    }
}
