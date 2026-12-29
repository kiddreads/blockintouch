// The activity log, notifications and toasts (from LauncherActivityLog.swift and LauncherNotifications.swift).

import SwiftUI

/// Activity's output, kept apart from LauncherModel so only Activity redraws for it.
@MainActor
final class LauncherActivityLog: ObservableObject {
    static let limit = 60_000, kept = 45_000
    @Published private(set) var shown = ""

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    func append(_ line: String) {
        guard !line.isEmpty else { return }
        Log.info(.launcher, line)
        shown += "[" + Self.clock.string(from: Date()) + "] " + line + "\n"
        if shown.utf8.count > Self.limit { shown = String(shown.suffix(Self.kept)) }
    }

    func clear() { shown = "" }
}

struct LauncherNotice: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case info, success, warning }
    var id = UUID()
    var kind: Kind
    var title: String
    var message: String
    var date = Date()
    var read = false

    var symbol: String {
        switch kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }
}

/// The notification list behind the bell, plus the toast that flashes each new one.
@MainActor
final class LauncherInbox: ObservableObject {
    private static let key = "launcherNotifications"
    @Published private(set) var items: [LauncherNotice] = []
    @Published private(set) var toast: LauncherNotice?
    private var toastTask: Task<Void, Never>?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([LauncherNotice].self, from: data) {
            items = saved
        }
    }

    var unreadCount: Int { items.filter { !$0.read }.count }

    func post(_ kind: LauncherNotice.Kind, _ title: String, _ message: String) {
        let notice = LauncherNotice(kind: kind, title: title, message: message)
        items.insert(notice, at: 0)
        items = Array(items.prefix(50))
        save()
        toast = notice
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        toast = nil
    }

    func markAllRead() {
        guard unreadCount > 0 else { return }
        for index in items.indices { items[index].read = true }
        save()
    }

    func dismiss(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func clear() {
        items = []
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
