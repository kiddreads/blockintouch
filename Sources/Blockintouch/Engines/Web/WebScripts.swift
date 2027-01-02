// The scripts put into the game's page (Resources/web-*.js) and the settings handed to them.

#if canImport(UIKit)
import SwiftUI
import UIKit

enum WebScripts {
    static func resource(_ name: String) throws -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw BlockintouchError.message("Part of Java (Web) is missing from this copy of Blockintouch.")
        }
        return text
    }

    /// The page bridge and the controls, closed over `config`.
    static func page(config: [String: Any]) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: config)
        return "(function (CFG) {\n" + (try resource("web-bridge")) + "\n" + (try resource("web-controls"))
            + "\n})(" + String(decoding: json, as: UTF8.self) + ");"
    }

    @MainActor
    static func config(profile: GameProfile, build: WebBuild, options: WebOptions, host: WebServerHost,
                       themeName: String, bindings: Any?, token: String, joinOverride: String? = nil) -> [String: Any] {
        let store = TouchStore.shared
        let touch = store.settings
        let chosen = store.layout(store.layoutID(for: profile))
        let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen.bounds.size
        let aspect = screen.map { Double(max($0.width, $0.height) / max(min($0.width, $0.height), 1)) } ?? 4.0 / 3
        let pack = options.gameControls ? nil : touch.packStyle.flatMap {
            TouchPackLibrary.skin($0, dpad: chosen.effectiveScheme.usesDpad, in: TouchPackStore.root)
        }
        let layout = touch.prepared(chosen, pack: pack, aspect: aspect)
        // Where a pack has no texture, the dark plates stand in, as in Horizon.
        let style = pack == nil ? touch.pixelStyle(for: layout) : .dark
        var servers: [[String: String]] = []
        var join = joinOverride ?? ""
        for server in options.servers {
            var address = server.address.trimmingCharacters(in: .whitespacesAndNewlines)
            if server.isDirect {
                guard let target = server.target else { continue }
                address = host.relayAddress(token, host: target.host, port: target.port)
            }
            servers.append(["addr": address, "name": server.name.isEmpty ? server.address : server.name])
            if join.isEmpty && server.id == options.joinServer { join = address }
        }
        let relay = options.relay.trimmingCharacters(in: .whitespacesAndNewlines)
        var config: [String: Any] = [
            "namespace": build.namespace,
            "version": build.version,
            "debug": options.debugLogs,
            "servers": servers,
            "relays": relay.isEmpty ? [[String: Any]]() : [["addr": relay, "comment": "My relay", "primary": true]],
            "joinServer": join,
            "blockFiles": !options.allowFiles,
            "ownControls": options.gameControls,
            "gamepad": options.mapController,
            "blockButton": options.blockButton,
            "fps": options.showStats,
            "icons": options.gameControls ? [String: String]()
                : style == nil ? icons : icons.merging(TouchPixelArt.webIcons) { _, pixel in pixel },
            "pixelStyle": style?.rawValue ?? "",
            "titles": Dictionary(uniqueKeysWithValues: TouchAction.allCases.map { ($0.rawValue, $0.title) } + [("block", "Block")]),
            "touch": [
                "style": touch.style.rawValue,
                "accent": touch.accent ?? hex((LauncherAccent(rawValue: themeName) ?? .green).face),
                "opacity": touch.opacity,
                "buttonScale": touch.buttonScale,
                "leftHanded": touch.leftHanded || layout.mirrored,
                "sensitivity": touch.sensitivity,
                "invertY": touch.invertY,
                "haptics": touch.haptics,
                "hideWithHardware": touch.hideWithHardware,
                // Bedrock's tap to interact is tap to use, hold to mine (at the crosshair here).
                "tapUses": touch.tapUses || layout.tapAim,
                "sprintLock": touch.sprintLock,
                "sprintFar": touch.sprintFar,
                "sneakToggles": touch.sneakToggles(in: chosen),
            ] as [String: Any],
        ]
        if let layoutData = try? JSONEncoder().encode(layout),
           let object = try? JSONSerialization.jsonObject(with: layoutData) {
            config["layout"] = object
        }
        if let pack {
            config["pack"] = pack.pictures
            config["packKeys"] = Dictionary(uniqueKeysWithValues: TouchAction.allCases.compactMap { action in
                (action == .pause ? "pause" : action.mapping).map { (action.rawValue, $0) }
            })
        }
        if let bindings { config["options"] = bindings }
        return config
    }

    private static func hex(_ color: Color) -> String {
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#3c8527" }
        let part = { (value: CGFloat) in Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", part(r), part(g), part(b))
    }

    /// The same symbols the launcher's touch panel uses, as pictures the page can show.
    @MainActor
    private static let icons: [String: String] = {
        var names = Dictionary(uniqueKeysWithValues: TouchAction.allCases.map { ($0.rawValue, $0.symbol) })
        names["block"] = "shield.fill"
        names["back"] = "chevron.backward"
        names["keyboard"] = "keyboard"
        names["up"] = "chevron.up"
        names["down"] = "chevron.down"
        names["left"] = "chevron.left"
        names["right"] = "chevron.right"
        let style = UIImage.SymbolConfiguration(pointSize: 44, weight: .bold)
        return names.compactMapValues { symbol in
            guard let image = UIImage(systemName: symbol, withConfiguration: style)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
            let data = UIGraphicsImageRenderer(size: image.size).pngData { _ in image.draw(at: .zero) }
            return "data:image/png;base64," + data.base64EncodedString()
        }
    }()
}
#endif
