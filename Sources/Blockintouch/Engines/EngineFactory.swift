import Foundation

/// Builds the engines. LauncherModel looks engines up by kind.
@MainActor
enum EngineFactory {
    static func make(accounts: AccountService, bedrock: BedrockLibrary, horizon: HorizonResources, settings: SettingsStore) -> [EngineKind: GameEngine] {
        [
            .bedrockIPA: BedrockEngine(library: bedrock),
            .horizon: HorizonEngine(accounts: accounts, resources: horizon, settings: settings),
            .geode: GeodeEngine(accounts: accounts),
            .amethyst: AmethystEngine(),
            .flame: FlameEngine(),
            .web: WebEngine(accounts: accounts, settings: settings),
        ]
    }
}
