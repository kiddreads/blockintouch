// Accounts, the Microsoft device-code sign-in and offline accounts.

import SwiftUI
import UIKit

struct AccountsPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        LauncherPageShell(title: "Your accounts", subtitle: "Microsoft sign-in · your Java profile and Xbox gamertag · offline names") {
            Button { model.signIn() } label: { Label("ADD MICROSOFT ACCOUNT", systemImage: "plus.circle.fill") }
                .buttonStyle(.chunky(.primary, height: 64))
            Button { model.sheet = .offlineAccount } label: { Label("ADD OFFLINE ACCOUNT", systemImage: "wifi.slash") }
                .buttonStyle(.chunky(.secondary, height: 64))
        } content: {
            LauncherColumns {
                if let error = model.accounts.lastError, !error.isEmpty {
                    LauncherGuidanceCard(title: "Account problem", message: error)
                }
                if model.accounts.accounts.isEmpty {
                    LauncherPanel(title: "SAVED ACCOUNTS") {
                        LauncherEmpty(title: "Connect your Microsoft account",
                                      message: "Java Edition with Horizon needs the account that owns Minecraft.",
                                      symbol: "person.crop.circle.fill")
                    }
                } else {
                    LazyVGrid(columns: look.columns(300), spacing: look.s(14)) {
                        ForEach(model.accounts.accounts) { account in card(account) }
                    }
                }
            } aside: {
                playingAs
                LauncherPanel(title: "GOOD TO KNOW") {
                    LauncherNote("One account is used everywhere. A Horizon installation can use a different one in its settings.")
                    LauncherNote("Sign-in happens on Microsoft’s site with a code. Blockintouch never sees your password.")
                    LauncherNote("Only the sign-in token is kept, on this device: in the Keychain, with an encrypted copy so re-signing the app doesn’t lose it.")
                    LauncherNote("An offline account is just a name, for singleplayer and LAN. It needs a Microsoft account that owns Java Edition on this device.")
                    LauncherNote("Minecraft for iOS (Bedrock) signs in inside the game itself.")
                }
            }
        }
    }

    private var playingAs: some View {
        let account = model.accounts.selected
        return LauncherPanel(title: "IN USE EVERYWHERE") {
            HStack(spacing: look.s(14)) {
                LauncherPortrait(name: account?.name ?? "?", skinURL: account?.skinURL, size: look.s(72))
                VStack(alignment: .leading, spacing: 4) {
                    Text(account?.name ?? "Not signed in").font(look.font(22, .heavy)).lineLimit(1)
                    if account?.isOffline == true {
                        LauncherBadge(text: "Offline", symbol: "wifi.slash", tint: LauncherLook.sand)
                    } else {
                        Text(account?.gamertag ?? "No gamertag").font(look.font(15)).foregroundStyle(look.muted).lineLimit(1)
                    }
                }
            }
        }
    }

    private func card(_ account: MinecraftAccount) -> some View {
        let selected = account.id == model.accounts.selected?.id
        return LauncherPanel(title: "", selected: selected) {
            HStack(spacing: look.s(14)) {
                LauncherPortrait(name: account.name, skinURL: account.skinURL, size: look.s(64))
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.name).font(look.font(22, .heavy)).lineLimit(1)
                    Text(account.isOffline ? "Singleplayer and LAN" : account.gamertag.map { "Xbox: " + $0 } ?? "No Xbox gamertag")
                        .font(look.font(15)).foregroundStyle(look.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if selected {
                LauncherBadge(text: "In use everywhere", symbol: "checkmark.circle.fill")
            }
            if account.isOffline {
                LauncherBadge(text: "Offline", symbol: "wifi.slash", tint: LauncherLook.sand)
                if !model.accounts.hasJavaOwner { LauncherNote(AccountService.offlineNeedsOwner) }
            } else if account.ownsJava {
                LauncherBadge(text: "Owns Java Edition", symbol: "checkmark.seal.fill")
            } else {
                LauncherBadge(text: "No Java Edition", symbol: "xmark.seal.fill", tint: LauncherLook.sand)
            }
            if !account.isOffline && account.ownsJava {
                Button { model.open(.skins(account.id)) } label: { Label("Skin and cape", systemImage: "tshirt.fill") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
            HStack(spacing: look.s(10)) {
                if selected {
                    Spacer(minLength: 0)
                } else {
                    Button {
                        model.accounts.use(account.id)
                    } label: {
                        Label("Use this account for everything", systemImage: "person.fill.checkmark")
                    }
                    .buttonStyle(.chunky(.primary, fill: true))
                }
                Button { model.confirmRemove(account) } label: { Image(systemName: "person.fill.xmark") }
                    .buttonStyle(.chunkyDestructive)
                    .accessibilityLabel("Remove " + account.name)
            }
        }
    }
}

/// A username is all an offline account is.
struct OfflineAccountSheet: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        LauncherSheetScaffold(title: "Add offline account", subtitle: "Singleplayer and LAN",
                              close: { model.sheet = nil }) {
            LauncherPanel(title: "USERNAME") {
                ChunkyField(placeholder: "3–16 letters, numbers or _", text: $name, onSubmit: add)
                    .textInputAutocapitalization(.never)
                if let error {
                    Text(error).font(look.font(15, .semibold)).foregroundStyle(LauncherLook.sand)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LauncherNote(AccountService.serversNeedMicrosoft)
                if !model.accounts.hasJavaOwner { LauncherNote(AccountService.offlineNeedsOwner) }
            }
        } footer: {
            HStack(spacing: look.s(12)) {
                Button("CANCEL") { model.sheet = nil }.buttonStyle(.chunky(.secondary, fill: true, height: 64))
                Button("ADD") { add() }
                    .buttonStyle(.chunky(.primary, fill: true, height: 64))
                    .disabled(name.isEmpty || !model.accounts.hasJavaOwner)
            }
        }
        .onChange(of: name) { _, _ in error = nil }
    }

    private func add() {
        error = model.accounts.addOffline(name: name)
        if error == nil { model.sheet = nil }
    }
}

/// "Go to microsoft.com/link and enter this code", as large as it goes.
struct SignInSheet: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var copied = false

    var body: some View {
        LauncherSheetScaffold(title: "Sign in to Microsoft", subtitle: "Use the account that owns Minecraft",
                              close: { close() }) {
            if let prompt = model.accounts.prompt {
                VStack(spacing: look.s(18)) {
                    Text("Enter this code at " + prompt.verificationURL.launcherShort)
                        .font(look.font(20, .bold)).multilineTextAlignment(.center)
                    Text(prompt.userCode)
                        .font(.system(size: look.s(64), weight: .black, design: .monospaced))
                        .tracking(4)
                        .lineLimit(1).minimumScaleFactor(0.4)
                        .padding(.vertical, look.s(22)).padding(.horizontal, look.s(14))
                        .frame(maxWidth: .infinity)
                        .background(look.surface, in: PixelCornerShape(step: 6))
                        .overlay(PixelCornerShape(step: 6).strokeBorder(look.mint, lineWidth: 3))
                        .textSelection(.enabled)
                        .accessibilityLabel("Code " + prompt.userCode.map(String.init).joined(separator: " "))
                    Button {
                        UIPasteboard.general.string = prompt.userCode
                        copied = true
                        ChunkyHaptics.success()
                    } label: {
                        Label(copied ? "COPIED" : "COPY CODE", systemImage: copied ? "checkmark" : "doc.on.doc.fill")
                    }
                    .buttonStyle(.chunky(.secondary, fill: true, height: 68))
                    Button {
                        UIPasteboard.general.string = prompt.userCode
                        copied = true
                        UIApplication.shared.open(prompt.verificationURL)
                    } label: {
                        Label("OPEN " + prompt.verificationURL.launcherShort.uppercased(), systemImage: "arrow.up.right.square.fill")
                    }
                    .buttonStyle(.chunky(.primary, fill: true, height: 76))
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        HStack(spacing: look.s(12)) {
                            ProgressView()
                            Text(remaining(prompt.expires, now: context.date))
                                .font(look.font(16)).foregroundStyle(look.muted).monospacedDigit()
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: look.s(16)) {
                    LauncherProgressRing(symbol: "person.fill", size: look.s(72))
                    LauncherNote(model.signingIn ? "Talking to Microsoft…" : "All done.")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, look.s(40))
            }
        } footer: {
            Button(model.signingIn ? "CANCEL SIGN-IN" : "CLOSE") { close() }
                .buttonStyle(.chunky(.secondary, fill: true))
        }
        .onChange(of: model.accounts.prompt?.userCode) { _, _ in copied = false }
    }

    private func close() {
        model.cancelSignIn()
        model.sheet = nil
    }

    private func remaining(_ expires: Date, now: Date) -> String {
        let seconds = Int(expires.timeIntervalSince(now))
        guard seconds > 0 else { return "The code expired. Cancel and try again." }
        return String(format: "Waiting for you · code expires in %d:%02d", seconds / 60, seconds % 60)
    }
}

extension URL {
    /// "microsoft.com/link" rather than the whole address.
    var launcherShort: String {
        let text = (host() ?? absoluteString) + path()
        return text.hasPrefix("www.") ? String(text.dropFirst(4)) : text
    }
}
