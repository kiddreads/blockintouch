import Foundation

/// Blockintouch.app carries two Java engines built from the same family of launchers: Amethyst
/// (Classic Java) and Geode. Their classes and C functions have the same names, and a process can
/// start Java only once, so only one of them may ever be loaded until Blockintouch is opened again.
@MainActor
enum JavaPayload {
    private(set) static var loaded: EngineKind?

    /// Call before dlopen; throws when the other engine is in this process.
    static func check(_ kind: EngineKind) throws {
        guard let loaded, loaded != kind else { return }
        Log.notice(.engines, "\(kind.title) not loaded: \(loaded.title) already is")
        throw BlockintouchError.message(
            "\(loaded.title) has been used since Blockintouch was opened, and only one Java engine can be loaded at a time. "
            + "Close Blockintouch in the app switcher, open it again, then start \(kind.title).")
    }

    static func claim(_ kind: EngineKind) { loaded = kind }
}
