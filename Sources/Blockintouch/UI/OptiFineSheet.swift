// OptiFine may only be handed out by its own site, so the player downloads it there (the way Crystall
// does it: Blockintouch takes the file their Download tap asks for) or picks a jar they already have.

import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct OptiFineSheet: View {
    let profile: GameProfile
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var working = false
    @State private var problem: String?
    @State private var picking = false

    /// The edition the installation asks for, nil for any.
    private var edition: String? {
        profile.options["loaderVersion"].flatMap {
            $0.isEmpty ? nil : JavaLoaders.normalized($0, loader: "optifine", minecraft: profile.version)
        }
    }

    var body: some View {
        LauncherSheetScaffold(title: "Get OptiFine", subtitle: "For Minecraft " + profile.version + " · from optifine.net",
                              close: { model.sheet = nil }, scrolls: false) {
            LauncherNote("Under “Minecraft \(profile.version)”, tap Download"
                         + (edition.map { " for \($0.replacingOccurrences(of: "_", with: " "))" } ?? "")
                         + ". On the next page tap Download again. Blockintouch installs the file and starts the game.")
            if working {
                HStack(spacing: look.s(12)) { ProgressView(); LauncherNote("Installing OptiFine…") }
            }
            if let problem { LauncherNote(problem) }
            OptiFinePage(minecraft: profile.version) { url, name in
                install(name) { try await Self.download(url) }
            }
            .frame(maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: look.radius(18)))
            .disabled(working)
            .opacity(working ? 0.5 : 1)
        } footer: {
            HStack(spacing: look.s(12)) {
                Button("Cancel") { model.sheet = nil }.buttonStyle(.chunky(.secondary, fill: true))
                Button("Choose a .jar file") { picking = true }
                    .buttonStyle(.chunky(.primary, fill: true))
                    .disabled(working)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "jar") ?? .data]) { result in
            guard case .success(let url) = result else { return }
            install(url.lastPathComponent) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent("optifine.jar")
                try? FileManager.default.removeItem(at: copy)
                try FileManager.default.copyItem(at: url, to: copy)
                return copy
            }
        }
    }

    private static func download(_ url: URL) async throws -> URL {
        let (file, response) = try await URLSession.shared.download(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw BlockintouchError.message("optifine.net answered HTTP \(status). Try again.") }
        let jar = FileManager.default.temporaryDirectory.appendingPathComponent("optifine.jar")
        try? FileManager.default.removeItem(at: jar)
        try FileManager.default.moveItem(at: file, to: jar)
        return jar
    }

    private func install(_ name: String, _ fetch: @escaping () async throws -> URL) {
        guard !working else { return }
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                let jar = try await fetch()
                defer { try? FileManager.default.removeItem(at: jar) }
                let store = profile.engine == .geode ? EmbeddedGeode.gameStore : EmbeddedJava.gameStore
                let installed = try await JavaLoaders.installOptiFine(jar, name: name, minecraft: profile.version, into: store)
                // closed meanwhile: it is installed, but don't start the game by surprise
                guard case .optifine? = model.sheet else { return }
                var updated = model.profiles.first { $0.id == profile.id } ?? profile
                if edition != nil && edition != installed {
                    updated.options["loaderVersion"] = installed
                    model.save(updated, isNew: false)
                }
                model.sheet = nil
                model.play(updated)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// OptiFine's download page. Their pages, adverts included, are left as they are.
private struct OptiFinePage: UIViewRepresentable {
    let minecraft: String
    /// The player asked for a file.
    let download: (URL, String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: URL(string: "https://optifine.net/downloads")!))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) { context.coordinator.page = self }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var page: OptiFinePage
        private var scrolled = false

        init(_ page: OptiFinePage) { self.page = page }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, url.scheme == "https", let host = url.host(),
                  host == "optifine.net" || host.hasSuffix(".optifine.net"), url.path().hasPrefix("/downloadx"),
                  let file = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "f" })?.value
            else { return .allow }
            page.download(url, file)
            return .cancel
        }

        // links that want a new window stay in this one
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            webView.load(action.request)
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !scrolled, webView.url?.path().hasPrefix("/downloads") == true,
                  page.minecraft.allSatisfy({ $0.isNumber || $0 == "." }) else { return }
            scrolled = true
            webView.evaluateJavaScript("for (var h of document.querySelectorAll('h2')) "
                + "if (h.textContent.trim() === 'Minecraft \(page.minecraft)') h.scrollIntoView();", completionHandler: nil)
        }
    }
}
