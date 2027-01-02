// Play, as Blockintosh's Bedrock and Java dashboards: key art, the Play bar beneath it, then what's next.

import SwiftUI

struct PlayPage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let profile = model.selectedProfile
        let readiness = profile.map { model.readiness(for: $0) }
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    hero(height: heroHeight(geometry.size.height), profile: profile)
                    playBar(profile: profile, readiness: readiness)
                    VStack(spacing: look.s(20)) {
                        guidance(profile: profile, readiness: readiness)
                        LauncherColumns {
                            recent
                        } aside: {
                            if let profile, profile.hasTools {
                                LauncherPanel(title: "THIS INSTALLATION") { InstallationTools(profile: profile) }
                            }
                            adventure(profile)
                            if let profile { enginePanel(profile) }
                        }
                        if model.settings.showActivityLog {
                            ActivityLogPanel(log: model.log, lines: 8)
                        }
                    }
                    .padding(look.pagePadding)
                }
            }
        }
    }

    private func heroHeight(_ available: CGFloat) -> CGFloat {
        look.compact ? max(130, min(260, available * 0.38)) : max(260, min(540, available * 0.52))
    }

    private func hero(height: CGFloat, profile: GameProfile?) -> some View {
        let bedrock = model.edition == .bedrock
        let preview = profile.flatMap { chosen in model.bedrock.builds.first { $0.id == chosen.version } }?.isPreview == true
        return ZStack {
            LauncherKeyArt(file: bedrock ? LauncherArt.iosKeyArt : LauncherArt.javaKeyArt)
            LinearGradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: look.s(8)) {
                if preview, let wordmark = LauncherArt.image(LauncherArt.previewWordmark) {
                    Image(uiImage: wordmark).resizable().scaledToFit()
                        .frame(maxWidth: look.s(440), maxHeight: min(look.s(120), height * 0.45))
                        .accessibilityLabel("Minecraft Preview")
                } else {
                    Text("MINECRAFT")
                        .font(.system(size: min(look.s(64), height * 0.22), weight: .black))
                        .tracking(3)
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .shadow(color: .black.opacity(0.8), radius: 0, x: 3, y: 4)
                }
                Text(model.edition.title.uppercased())
                    .font(look.font(16, .heavy)).tracking(3)
                    .padding(.horizontal, look.s(12)).padding(.vertical, look.s(6))
                    .background(Color.black.opacity(0.5))
                Spacer(minLength: 0)
                HStack(alignment: .bottom) {
                    if !look.compact {
                        LauncherEditionSwitcher().frame(maxWidth: look.s(360))
                            .padding(look.s(8))
                            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: look.radius(34, 8)))
                    }
                    Spacer(minLength: 0)
                    if let profile {
                        Text(heroNote(profile))
                            .font(look.font(15, .semibold)).multilineTextAlignment(.trailing)
                            .shadow(color: .black.opacity(0.8), radius: 3, y: 1)
                            .lineLimit(2)
                    }
                }
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, look.s(18)).padding(.vertical, look.s(14))
        }
        .frame(height: height)
        .clipped()
    }

    private func heroNote(_ profile: GameProfile) -> String {
        switch profile.engine {
        case .bedrockIPA: BedrockRuntime.shared.runsInApp ? "Your Minecraft for iOS, played right here."
                                                        : "Your Minecraft for iOS, run through LiveContainer."
        case .horizon: "Horizon: rebuilt natively in Rust, on Metal."
        case .geode: "Geode: the original Java game, drawn with Metal. It needs JIT."
        case .amethyst: EmbeddedJava.active ? "Classic Java, played right here. It needs JIT."
                                            : "Classic Java runs in Amethyst. It needs JIT."
        case .flame: "Flame: the original Java game, in its own app."
        case .web: "Your own Java browser build, inside Blockintouch. No JIT."
        }
    }

    // MARK: Play bar

    @ViewBuilder private func playBar(profile: GameProfile?, readiness: EngineReadiness?) -> some View {
        VStack(spacing: look.s(12)) {
            OfflineBadge(fill: true)
            if look.isWide {
                HStack(spacing: look.s(16)) {
                    picker(profile).frame(maxWidth: .infinity)
                    playButton(profile: profile, readiness: readiness).frame(width: look.s(320))
                    accountChip.frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: look.s(12)) {
                    playButton(profile: profile, readiness: readiness)
                    if look.contentWidth >= 520 {
                        HStack(spacing: look.s(12)) {
                            picker(profile)
                            accountChip
                        }
                    } else {
                        picker(profile)
                        accountChip
                    }
                }
            }
        }
        .padding(.horizontal, look.pagePadding)
        .padding(.vertical, look.s(14))
        .background(look.bar)
        .overlay(alignment: .top) { Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1) }
    }

    private func picker(_ profile: GameProfile?) -> some View {
        Button {
            if profile == nil { newInstallation() } else { model.sheet = .profiles }
        } label: {
            HStack(spacing: look.s(12)) {
                LauncherProfileIcon(icon: profile?.icon ?? model.edition.launcherArt, size: look.s(56))
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile?.name ?? "No installation").font(look.font(19, .bold)).lineLimit(1)
                    Text(profile?.launcherVersionText ?? "Create one to play")
                        .font(look.font(15)).foregroundStyle(look.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(look.font(16, .bold)).foregroundStyle(look.muted)
            }
            .padding(look.s(10))
            .frame(minHeight: look.s(76))
            .background(look.text.opacity(0.06), in: RoundedRectangle(cornerRadius: look.radius(20)))
        }
        .buttonStyle(ChunkyTileStyle())
        .disabled(model.launch != nil)
        .accessibilityLabel("Installation: " + (profile?.name ?? "none"))
        .accessibilityHint("Chooses another installation")
    }

    @ViewBuilder private func playButton(profile: GameProfile?, readiness: EngineReadiness?) -> some View {
        if let launch = model.launch {
            VStack(spacing: look.s(10)) {
                Button { model.cancelLaunch() } label: {
                    HStack(spacing: look.s(12)) {
                        LauncherProgressRing(fraction: launch.progress.fraction, symbol: "xmark", tint: .white, size: look.s(40))
                        Text(launch.cancelling ? "CANCELLING" : "CANCEL")
                    }
                }
                .buttonStyle(PlayButtonStyle(stop: true))
                .disabled(launch.cancelling)
                Text(launch.progress.title + (launch.progress.detail.isEmpty ? "" : " · " + launch.progress.detail))
                    .font(look.font(15, .semibold)).foregroundStyle(look.muted)
                    .lineLimit(2).multilineTextAlignment(.center)
                if let fraction = launch.progress.fraction {
                    ProgressView(value: min(1, max(0, fraction))).tint(look.mint)
                }
            }
        } else if let profile {
            switch readiness {
            case .needsSetup:
                Button { model.fixSetup(for: profile) } label: {
                    Label("SET UP", systemImage: "wrench.and.screwdriver.fill")
                }
                .buttonStyle(PlayButtonStyle())
            case .unavailable:
                Button("PLAY") {}.buttonStyle(PlayButtonStyle()).disabled(true)
            default:
                Button(model.needsDownload(profile) ? "DOWNLOAD & PLAY" : "PLAY") { model.play(profile) }
                    .buttonStyle(PlayButtonStyle())
                    .disabled(model.working != nil)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityHint("Starts " + profile.name)
            }
        } else {
            Button("NEW INSTALLATION") { newInstallation() }.buttonStyle(PlayButtonStyle())
        }
    }

    private var accountChip: some View {
        let account = model.accounts.selected
        let own = model.selectedProfile.flatMap { $0.engine == .horizon || $0.engine == .geode || $0.engine == .web ? model.accounts.account(for: $0) : nil }
            .flatMap { $0.id == account?.id ? nil : $0 }
        return Button { model.page = .accounts } label: {
            HStack(spacing: look.s(12)) {
                LauncherPortrait(name: account?.name ?? "?", skinURL: account?.skinURL, size: look.s(52))
                VStack(alignment: .leading, spacing: 2) {
                    Text(account?.name ?? "Sign in").font(look.font(18, .bold)).lineLimit(1)
                    Text(model.selectedProfile?.engine == .flame ? "Flame signs in on its own"
                         : own.map { "This installation uses " + $0.name } ?? account.map { $0.isOffline ? "Offline account" : $0.ownsJava ? "Java Edition owner" : $0.gamertag ?? "Microsoft account" }
                         ?? (model.edition == .java ? "Needed for Java Edition" : "Optional for Bedrock"))
                        .font(look.font(15)).foregroundStyle(look.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(look.font(16, .bold)).foregroundStyle(look.muted)
            }
            .padding(look.s(10))
            .frame(minHeight: look.s(76))
            .background(look.text.opacity(0.06), in: RoundedRectangle(cornerRadius: look.radius(20)))
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityLabel("Account: " + (account?.name ?? "not signed in"))
    }

    private func newInstallation() {
        model.sheet = .editor(nil, model.edition == .bedrock ? .bedrockIPA : .horizon)
    }

    // MARK: Below the bar

    @ViewBuilder private func guidance(profile: GameProfile?, readiness: EngineReadiness?) -> some View {
        if let profile, let readiness, model.launch == nil {
            switch readiness {
            case .needsSetup(let reason):
                LauncherGuidanceCard(title: "Almost ready to play", message: reason,
                                     symbol: "wrench.and.screwdriver.fill", buttonTitle: fixTitle(profile)) {
                    model.fixSetup(for: profile)
                }
            case .unavailable(let reason):
                LauncherGuidanceCard(title: "Not available here", message: reason,
                                     symbol: "nosign", buttonTitle: "Change installation") {
                    model.sheet = .editor(profile, profile.engine)
                }
            case .ready:
                if model.needsJavaAccount(profile) {
                    LauncherGuidanceCard(title: "Sign in to play",
                                         message: "Horizon needs a Microsoft account that owns Minecraft: Java Edition.",
                                         symbol: "person.crop.circle.badge.exclamationmark",
                                         buttonTitle: "Sign in with Microsoft") { model.signIn() }
                } else if model.needsDownload(profile) {
                    LauncherGuidanceCard(title: "Download needed",
                                         message: "Play downloads Minecraft \(profile.version) first: about \(LauncherFormat.bytes(HorizonResources.estimatedDownloadBytes)).",
                                         symbol: "arrow.down.circle.fill",
                                         buttonTitle: "Open Versions") { model.page = .library }
                }
                if profile.engine == .horizon, model.accounts.account(for: profile)?.isOffline == true,
                   profile.options["server"]?.isEmpty == false {
                    LauncherGuidanceCard(title: "Offline account", message: AccountService.serversNeedMicrosoft,
                                         symbol: "wifi.slash")
                }
            }
        } else if profile == nil {
            LauncherGuidanceCard(title: "Set up \(model.edition.title)",
                                 message: model.edition == .bedrock
                                     ? "Import your own Minecraft for iOS IPA, and an installation is made for you."
                                     : "Download Minecraft in Versions, or pick any other Java version there.",
                                 symbol: "sparkles",
                                 buttonTitle: model.edition == .bedrock ? "Open Bedrock Builds" : "Open Versions") {
                model.page = model.edition == .bedrock ? .builds : .library
            }
        }
    }

    private func fixTitle(_ profile: GameProfile) -> String {
        switch profile.engine {
        case .bedrockIPA: "Fix in Bedrock Builds"
        case .horizon:
            !model.needsJavaAccount(profile) ? "Open Versions"
                : model.accounts.account(for: profile) == nil ? "Sign in with Microsoft" : "Choose an account"
        case .geode:
            !model.needsJavaAccount(profile) ? "Choose a version"
                : model.accounts.account(for: profile) == nil ? "Sign in with Microsoft" : "Choose an account"
        case .amethyst: "How to set up Classic Java"
        case .flame: FlameApp.problem(profile) == nil && !FlameApp.available ? "Get Flame" : "Change installation"
        case .web: model.webBuilds.builds.isEmpty ? "Import a web client" : "Choose a web client"
        }
    }

    private var recent: some View {
        let list = Array(model.profiles(for: model.edition).prefix(4))
        return LauncherPanel(title: "RECENT INSTALLATIONS") {
            if list.isEmpty {
                LauncherNote("Your installations show up here.")
            } else {
                VStack(spacing: look.s(10)) {
                    ForEach(list) { profile in recentRow(profile) }
                }
            }
            Button("All installations") { model.page = .installations }.buttonStyle(.chunky(.secondary, fill: true))
        }
    }

    private func recentRow(_ profile: GameProfile) -> some View {
        let selected = profile.id == model.selectedProfile?.id
        return HStack(spacing: look.s(10)) {
            Button { model.select(profile) } label: {
                HStack(spacing: look.s(12)) {
                    LauncherProfileIcon(icon: profile.icon, size: look.s(52))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.name).font(look.font(18, .bold)).lineLimit(1)
                        Text(LauncherFormat.lastPlayed(profile.lastPlayed) + " · " + LauncherFormat.playtime(profile.playSeconds))
                            .font(look.font(15)).foregroundStyle(look.muted).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: look.s(64))
            }
            .buttonStyle(ChunkyTileStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button { model.play(profile) } label: { Image(systemName: "play.fill") }
                .buttonStyle(.chunkyPrimary)
                .disabled(model.launch != nil)
                .accessibilityLabel("Play " + profile.name)
        }
        .padding(look.s(10))
        .background(look.text.opacity(selected ? 0.09 : 0.04), in: RoundedRectangle(cornerRadius: look.radius(18)))
        .overlay(RoundedRectangle(cornerRadius: look.radius(18)).strokeBorder(selected ? look.mint.opacity(0.6) : .clear, lineWidth: 2))
    }

    private func adventure(_ profile: GameProfile?) -> some View {
        let all = model.profiles(for: model.edition)
        let total = all.reduce(0) { $0 + $1.playSeconds }
        let last = all.compactMap(\.lastPlayed).max()
        return LauncherPanel(title: "YOUR ADVENTURE") {
            LauncherDetail(title: "Playtime", value: LauncherFormat.playtime(total))
            if let profile {
                LauncherDivider()
                LauncherDetail(title: profile.name, value: LauncherFormat.playtime(profile.playSeconds))
            }
            LauncherDivider()
            LauncherDetail(title: "Last played", value: last.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never")
        }
    }

    private func enginePanel(_ profile: GameProfile) -> some View {
        LauncherPanel(title: "ENGINE") {
            Text(profile.engine.title).font(look.font(22, .heavy))
            EngineBadges(engine: profile.engine)
            LauncherNote(profile.engine.launcherBlurb)
            if profile.engine == .web {
                Button { model.sheet = .webSettings(profile) } label: {
                    Label("Java (Web) settings", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.chunky(.secondary, fill: true))
            }
            if profile.engine == .flame {
                Button { model.sheet = .flameHelp } label: { Label("Flame setup", systemImage: "flame.fill") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
            if profile.engine == .geode {
                Button { model.sheet = .geode } label: { Label("Geode settings", systemImage: "slider.horizontal.3") }
                    .buttonStyle(.chunky(.secondary, fill: true))
            }
        }
    }
}

extension EngineKind {
    @MainActor var launcherBlurb: String {
        switch self {
        case .bedrockIPA: BedrockRuntime.shared.runsInApp
            ? "Bring your own Minecraft for iOS IPA. Blockintouch runs it right here."
            : "Bring your own Minecraft for iOS IPA. Blockintouch hands it to LiveContainer and launches it from there."
        case .horizon: "Minecraft Java 26.4.1 rewritten in Rust, drawing with Metal. Fast, and no JIT needed."
        case .geode: "The original Java game in every version, 26.x too, with Fabric, Quilt, NeoForge, Forge or OptiFine, drawn with Metal. Based on Crystall. Needs JIT."
        case .amethyst: EmbeddedJava.active
            ? "The original Java game on a JVM, with Fabric, Quilt, NeoForge, Forge or OptiFine, run right here by Blockintouch's built-in Java. Needs JIT."
            : "The original Java game on a JVM. Play opens the Amethyst app, which needs JIT; you choose the version there."
        case .flame: "The original Java game in FlameLauncher BT, a separate app with its own sign-in, worlds and mods. "
            + "With JIT, or without it up to 1.21.11. Based on FlameLauncher for iOS by Donghyun Yang and contributors, "
            + "AGPL-3.0; modified, not endorsed by them."
        case .web: "Minecraft Java as a browser game: bring your own Eaglercraft file. No JIT needed."
        }
    }
}

struct EngineBadges: View {
    let engine: EngineKind
    @Environment(\.look) private var look

    var body: some View {
        LauncherFlow(spacing: look.s(8)) {
            switch engine {
            case .bedrockIPA:
                LauncherBadge(text: "Bedrock", symbol: "iphone")
                if !BedrockRuntime.shared.runsInApp {
                    LauncherBadge(text: "Needs LiveContainer", symbol: "shippingbox.fill", tint: LauncherLook.sand)
                }
            case .horizon:
                LauncherBadge(text: "Recommended · #1", symbol: "star.fill")
                LauncherBadge(text: "Native", symbol: "bolt.fill")
            case .geode:
                LauncherBadge(text: "Based on Crystall", symbol: "diamond.fill")
                LauncherBadge(text: "Every version", symbol: "square.stack.3d.up.fill")
                if GeodeSettings.shared.withoutJIT {
                    LauncherBadge(text: "JIT off where possible", symbol: "tortoise.fill", tint: LauncherLook.sand)
                } else {
                    LauncherBadge(text: "Needs JIT", symbol: "exclamationmark.triangle.fill", tint: LauncherLook.sand)
                }
            case .amethyst:
                LauncherBadge(text: "Needs JIT", symbol: "exclamationmark.triangle.fill", tint: LauncherLook.sand)
                if EmbeddedJava.active {
                    LauncherBadge(text: "Built in · beta", symbol: "cup.and.saucer.fill")
                } else {
                    LauncherBadge(text: "Opens Amethyst", symbol: "arrow.up.forward.app.fill")
                }
            case .flame:
                LauncherBadge(text: "Based on FlameLauncher", symbol: "flame.fill")
                LauncherBadge(text: "Opens Flame", symbol: "arrow.up.forward.app.fill")
                LauncherBadge(text: "JIT or interpreter", symbol: "tortoise.fill", tint: LauncherLook.sand)
            case .web:
                LauncherBadge(text: "Your own file", symbol: "doc.fill")
                LauncherBadge(text: "No JIT", symbol: "globe")
            }
        }
    }
}
