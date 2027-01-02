// SERVICE CONTRACTS: the value types the services share with the UI. The service classes the UI
// calls live in their own files (Core/, Accounts/, Engines/).

import Foundation

/// A Microsoft device-code prompt, shown as a big sheet: "Go to microsoft.com/link, enter CODE".
struct DeviceCodePrompt: Equatable, Sendable {
    var userCode: String
    var verificationURL: URL
    var expires: Date
}

/// Launcher settings, persisted to AppPaths.state/settings.json.
struct LauncherSettings: Codable, Equatable, Sendable {
    static let schema = 1
    var schemaVersion = LauncherSettings.schema
    var theme: String = "green"              // accent theme key, like Blockintosh's theme colours
    var classicLook: Bool = false            // Blockintosh "classic look" toggle
    var uiScale: Double = 1.0                // 1.0 chunky default, 1.25 extra chunky
    var horizonRenderDistance: Int = 10
    var horizonFullscreen: Bool = true
    var horizonPowerSaver: String = "auto"   // HorizonPowerSaver.Choice
    var keepScreenAwake: Bool = true
    var showActivityLog: Bool = false
    /// Turn on JIT with the built-in enabler before an engine that wants it (Classic Java, Geode).
    var jitAutoEnable: Bool = true
    /// The account each engine last played as, keyed by EngineKind.rawValue.
    var lastAccounts: [String: String] = [:]
    var msaClientID: String = "00000000402b5328" // same Microsoft client Blockintosh's Java sign-in uses
}
