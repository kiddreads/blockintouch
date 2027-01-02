// Blockintouch: a touch launcher for Minecraft, in the spirit of Blockintosh. AGPL-3.0.

import SwiftUI

// Started from main.m (LauncherEntry.swift), which first hands the process to Minecraft when one is waiting.
@MainActor
struct BlockintouchApp: App {
    @UIApplicationDelegateAdaptor(QuickActionDelegate.self) private var quickActions
    @StateObject private var model = LauncherModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            LauncherRootView()
                .environmentObject(model)
                .onOpenURL { model.open($0) }
                .task { model.renewAccount() }
                .task { model.lookForUpdate() }
                .task {
                    model.updateShortcuts()
                    model.takeLaunchRequest()
                }
                .onReceive(NotificationCenter.default.publisher(for: LaunchRequest.posted)) { _ in model.takeLaunchRequest() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refresh()
                model.renewAccount()
            } else {
                model.updateShortcuts()
            }
        }
    }
}
