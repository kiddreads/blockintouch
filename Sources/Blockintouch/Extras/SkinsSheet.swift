// The account's skin and cape, changed through Mojang's profile service.

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SkinsSheet: View {
    let account: MinecraftAccount
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var textures: PlayerTextures?
    @State private var worn: UIImage?
    @State private var capes: [String: UIImage] = [:]
    /// A file picked but not yet worn.
    @State private var picked: Data?
    @State private var pickedImage: UIImage?
    @State private var slim = false
    @State private var busy: String?
    @State private var message: String?
    @State private var importing = false
    @State private var resetting = false
    /// Held in memory while the sheet is open, never written or logged.
    @State private var token: String?

    var body: some View {
        LauncherSheetScaffold(title: "Skin and cape", subtitle: account.name, close: { model.sheet = nil }) {
            if let busy { LauncherProgressCard(progress: TaskProgress(title: busy)) }
            ExtrasMessage(text: message)
            if textures != nil {
                skinPanel
                capePanel
            } else if busy == nil {
                Button("TRY AGAIN") { run("Loading your skin") { _ in } }.buttonStyle(.chunky(.primary, fill: true))
            }
        } footer: {
            Button("DONE") { model.sheet = nil }.buttonStyle(.chunky(.primary, fill: true))
        }
        .task { run("Loading your skin") { _ in } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png]) { result in
            if case .success(let file) = result { pick(file) }
        }
        .confirmationDialog("Go back to the default skin?", isPresented: $resetting, titleVisibility: .visible) {
            Button("Use the default skin", role: .destructive) {
                run("Changing your skin") { token in
                    await keepCurrent()
                    try await SkinService.send(SkinService.resetRequest(token: token))
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var skinPanel: some View {
        LauncherPanel(title: pickedImage == nil ? "YOUR SKIN" : "NEW SKIN") {
            if let image = pickedImage.map({ front($0, slim: slim) }) ?? worn.map({ front($0, slim: textures?.skin?.slim == true) }) {
                Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                    .frame(maxWidth: .infinity).frame(height: look.s(220))
                    .accessibilityLabel("Your player, from the front")
            } else {
                LauncherNote("This account wears the default skin.")
            }
            if let picked {
                HStack(spacing: look.s(8)) {
                    ChunkyChoice(title: "Classic arms", selected: !slim) { slim = false }
                    ChunkyChoice(title: "Slim arms", selected: slim) { slim = true }
                }
                Button("WEAR THIS SKIN") {
                    let slim = slim
                    run("Uploading your skin") { token in
                        await keepCurrent()
                        try await SkinService.send(SkinService.uploadRequest(
                            picked, slim: slim, token: token, boundary: "Blockintouch" + UUID().uuidString))
                        self.picked = nil
                        pickedImage = nil
                    }
                }
                .buttonStyle(.chunky(.primary, fill: true))
                Button("Never mind") {
                    self.picked = nil
                    pickedImage = nil
                }
                .buttonStyle(.chunky(.secondary, fill: true))
            } else {
                Button { importing = true } label: { Label("Choose a skin file", systemImage: "photo.badge.plus") }
                    .buttonStyle(.chunky(.primary, fill: true))
                Button("Use the default skin") { resetting = true }.buttonStyle(.chunky(.secondary, fill: true))
                LauncherNote("Before a change, the skin you wear is saved in the Files app under Blockintouch → Skins.")
            }
        }
        .disabled(busy != nil)
    }

    private var capePanel: some View {
        LauncherPanel(title: "CAPES") {
            if textures?.capes.isEmpty != false {
                LauncherNote("This account has no capes. Mojang gives them out for events.")
            }
            ForEach(textures?.capes ?? []) { cape in
                HStack(spacing: look.s(12)) {
                    if let image = capes[cape.id] {
                        Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                            .frame(width: look.s(40), height: look.s(64))
                    }
                    Text(cape.name).font(look.font(18, .bold)).lineLimit(2)
                    Spacer(minLength: 0)
                    Button(cape.active ? "Take off" : "Wear") {
                        let id = cape.active ? nil : cape.id
                        run("Changing your cape") { token in
                            try await SkinService.send(SkinService.capeRequest(id, token: token))
                        }
                    }
                    .buttonStyle(.chunky(cape.active ? .secondary : .primary))
                }
            }
        }
        .disabled(busy != nil)
    }

    private func pick(_ file: URL) {
        message = nil
        do {
            let data = try Files.reading(file) { try Data(contentsOf: $0) }
            if let problem = SkinFile.problem(data) {
                message = problem
                return
            }
            guard let image = UIImage(data: data) else { return }
            picked = data
            pickedImage = image
        } catch {
            message = error.localizedDescription
        }
    }

    /// Does `work` with a current token, then reads the profile again.
    private func run(_ title: String, _ work: @escaping @MainActor (String) async throws -> Void) {
        guard busy == nil else { return }
        busy = title
        message = nil
        Task {
            do {
                try await withToken(work)
                try await withToken { try await show($0) }
            } catch is CancellationError {
            } catch {
                message = error.localizedDescription
            }
            busy = nil
        }
    }

    /// Renews the sign-in once when Mojang no longer takes the token.
    private func withToken(_ work: @MainActor (String) async throws -> Void) async throws {
        do {
            try await work(try await currentToken())
        } catch let refused as SkinService.Refused where refused.status == 401 {
            token = nil
            try await work(try await currentToken())
        }
    }

    private func currentToken() async throws -> String {
        if let token { return token }
        let session = try await model.accounts.session(for: account)
        guard !session.isOffline else {
            throw BlockintouchError.message("Skins need an internet connection and a current Microsoft sign-in.")
        }
        token = session.access_token
        return session.access_token
    }

    private func show(_ token: String) async throws {
        let found = try SkinService.textures(from: await SkinService.send(SkinService.profileRequest(token: token)))
        if let skin = found.skin, skin.active {
            worn = UIImage(data: try await SkinService.picture(skin.url))
        } else {
            worn = nil
        }
        for cape in found.capes where capes[cape.id] == nil {
            guard let data = try? await SkinService.picture(cape.url), let image = UIImage(data: data)?.cgImage,
                  let front = image.cropping(to: SkinFile.capeFront(width: image.width)) else { continue }
            capes[cape.id] = UIImage(cgImage: front)
        }
        textures = found
        model.accounts.updateSkin(found.skin?.url.absoluteString, for: account.uuid)
    }

    /// The skin being replaced, as a file, so it can be put back.
    private func keepCurrent() async {
        guard let skin = textures?.skin, let data = try? await SkinService.picture(skin.url) else { return }
        let folder = AppPaths.ensure(AppPaths.documents.appendingPathComponent("Skins", isDirectory: true))
        let name = Files.safeName("\(account.name) \(skin.slim ? "slim" : "classic") \(skin.url.lastPathComponent.prefix(8)).png")
        let file = folder.appendingPathComponent(name)
        if !Files.exists(file) { try? data.write(to: file, options: .atomic) }
    }

    /// The player from the front, drawn from the skin picture.
    private func front(_ skin: UIImage, slim: Bool) -> UIImage {
        guard let picture = skin.cgImage else { return skin }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let unit: CGFloat = 12
        return UIGraphicsImageRenderer(size: CGSize(width: 16 * unit, height: 32 * unit), format: format).image { context in
            context.cgContext.interpolationQuality = .none
            for part in SkinFile.front(slim: slim, legacy: picture.height == 32) {
                guard let cut = picture.cropping(to: part.source) else { continue }
                let target = part.target.applying(CGAffineTransform(scaleX: unit, y: unit))
                UIImage(cgImage: cut, scale: 1, orientation: part.mirrored ? .upMirrored : .up).draw(in: target)
            }
        }
    }
}
