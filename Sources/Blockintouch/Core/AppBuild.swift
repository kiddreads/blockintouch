// Which Blockintouch this is. tools/stamp-build.sh writes the build number and the commit into the
// finished app's Info.plist in CI, so a log or a screenshot says which release it came from.

import Foundation

enum AppBuild {
    /// "0.1.0"
    static var version: String { string("CFBundleShortVersionString") ?? "development" }
    /// The release's number ("78" for build-78). nil in a build made outside GitHub Actions.
    static var number: String? { string("BTBuildNumber") }
    /// The commit it was built from, shortened.
    static var commit: String? { string("BTCommit") }

    /// For the sidebar: "build 78", or the version when there is no number.
    static var short: String { number.map { "build \($0)" } ?? version }

    /// For logs and Settings: "0.1.0, build 78 (4baeb7e)".
    static var full: String { describe(version: version, number: number, commit: commit) }

    static func describe(version: String, number: String?, commit: String?) -> String {
        var text = version
        if let number { text += ", build \(number)" }
        if let commit { text += " (\(commit))" }
        if number == nil, commit == nil { text += " (local build)" }
        return text
    }

    private static func string(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else { return nil }
        return value
    }
}
