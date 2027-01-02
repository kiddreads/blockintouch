// The launcher's chrome, laid out as Blockintosh's LauncherChrome.swift: a sidebar with the account and games,
// a header of underlined tabs, then the page. iPhone gets a tab bar (portrait) or a rail (landscape).

import SwiftUI

struct LauncherRootView: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.verticalSizeClass) private var verticalSize

    var body: some View {
        GeometryReader { geometry in
            let compact = horizontalSize == .compact || verticalSize == .compact
            let landscape = geometry.size.width > geometry.size.height
            let scale = CGFloat(min(1.4, max(1, model.settings.uiScale)))
            let sidebar = compact ? (landscape ? 92 * scale : 0) : (geometry.size.width < 960 ? 232 : 280) * scale
            let look = model.look(compact: compact, contentWidth: geometry.size.width - sidebar)

            ZStack {
                look.content.ignoresSafeArea()
                if !compact {
                    HStack(spacing: 0) {
                        LauncherSidebar(width: sidebar)
                        VStack(spacing: 0) {
                            LauncherHeader()
                            LauncherPageContent()
                        }
                    }
                } else if landscape {
                    HStack(spacing: 0) {
                        LauncherRail(width: sidebar)
                        VStack(spacing: 0) {
                            LauncherCompactHeader()
                            LauncherPageContent()
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        LauncherCompactHeader()
                        LauncherPageContent()
                        LauncherTabBar()
                    }
                }
                LauncherOverlays()
                if model.onboardingShown {
                    OnboardingView().transition(.opacity).zIndex(1).accessibilityAddTraits(.isModal)
                }
                if let alert = model.alert {
                    LauncherAlertCard(alert: alert).zIndex(2)
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.onboardingShown)
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.alert?.id)
            .modifier(LauncherPresentations(look: look))
            .environment(\.look, look)
            .foregroundStyle(look.text)
            .tint(look.mint)
        }
        .preferredColorScheme(model.settings.classicLook ? nil : .dark)
    }
}

/// The sheets, file picker and file-choice dialog, all from one place.
private struct LauncherPresentations: ViewModifier {
    @EnvironmentObject private var model: LauncherModel
    let look: LauncherLook

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.sheet, onDismiss: {
                if model.sheet == nil && model.signingIn { model.cancelSignIn() }
            }) { sheet in
                sheetBody(sheet)
                    .environmentObject(model)
                    .environment(\.look, look)
                    .foregroundStyle(look.text)
                    .tint(look.mint)
                    .preferredColorScheme(look.classic ? nil : .dark)
            }
            .fileImporter(isPresented: $model.importerShown, allowedContentTypes: model.importTypes,
                          allowsMultipleSelection: model.importRequest?.takesSeveral == true) { result in
                model.picked(result)
            }
            .confirmationDialog("What is this file?",
                                isPresented: Binding(get: { model.openedFile != nil }, set: { if !$0 { model.openedFile = nil } }),
                                titleVisibility: .visible, presenting: model.openedFile) { url in
                if ["zip", ""].contains(url.pathExtension.lowercased()) {
                    Button("Horizon resources") {
                        model.edition = .java
                        model.page = .horizon
                        model.runImport(.horizon, from: url)
                    }
                    Button("Java (Web) client") {
                        model.edition = .java
                        model.page = .library
                        model.runImport(.webBuild, from: url)
                    }
                }
                ForEach(GameEdition.allCases) { edition in
                    if let profile = model.selectedProfile(for: edition) {
                        Button("Add to " + profile.name) {
                            model.select(profile)
                            model.page = .content
                            model.runImport(.content(profile), from: url)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { url in Text(url.lastPathComponent) }
    }

    @ViewBuilder private func sheetBody(_ sheet: LauncherSheet) -> some View {
        switch sheet {
        case .signIn: SignInSheet()
        case .offlineAccount: OfflineAccountSheet()
        case .share(let url): LauncherShareSheet(items: [url]).ignoresSafeArea()
        case .notifications: NotificationsSheet()
        case .editor(let profile, let engine): ProfileEditorSheet(original: profile, engine: engine)
        case .profiles: ProfilePickerSheet()
        case .classicHelp: ClassicJavaHelpSheet()
        case .flameHelp: FlameSheet()
        case .geode: GeodeSheet()
        case .webSettings(let profile): WebSettingsSheet(profile: profile)
        case .optifine(let profile): OptiFineSheet(profile: profile)
        case .jarReport(let batch, let profile): JarReportSheet(batch: batch, profile: profile)
        case .extras(let sheet): ExtrasSheetView(sheet: sheet)
        }
    }
}

struct LauncherPageContent: View {
    @EnvironmentObject private var model: LauncherModel

    var body: some View {
        Group {
            switch model.page {
            case .play: PlayPage()
            case .installations: ProfilesPage()
            case .content: ContentPage()
            case .mods: ModsPage()
            case .builds: BuildsPage()
            case .horizon: HorizonPage()
            case .library: LibraryPage()
            case .accounts: AccountsPage()
            case .activity: ActivityPage()
            case .settings: SettingsPage()
            case .storage: StoragePage()
            case .more: MorePage()
            }
        }
        .id(model.page.rawValue + ":" + model.edition.rawValue)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }
}

extension LauncherModel {
    /// A game in the sidebar: it keeps the tab it was on when that tab exists for the game.
    func choose(_ edition: GameEdition) {
        let keep = LauncherPage.tabs(for: edition).contains(page)
        self.edition = edition
        if !keep {
            // Builds and Horizon Setup are each other's counterpart
            page = page == .builds ? .horizon : page == .horizon ? .builds : .play
        }
    }
}

extension GameEdition {
    var launcherArt: String { self == .bedrock ? LauncherArt.bedrockBlock : LauncherArt.grassBlock }
    var launcherShortTitle: String { self == .bedrock ? "Bedrock" : "Java" }
}

// MARK: - iPad sidebar

struct LauncherSidebar: View {
    let width: CGFloat
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    accountChip.padding(look.s(10))
                    Rectangle().fill(Color.black.opacity(0.35)).frame(height: 1)
                    VStack(spacing: 0) {
                        ForEach(GameEdition.allCases) { edition in
                            item(selected: model.page.isGameTab && model.edition == edition, label: edition.title) {
                                model.choose(edition)
                            } content: {
                                LauncherAssetImage(file: edition.launcherArt).frame(width: look.s(40), height: look.s(40))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("MINECRAFT").font(look.font(13, .semibold))
                                    Text(edition.title.uppercased()).font(look.font(16, .heavy))
                                        .lineLimit(1).minimumScaleFactor(0.7)
                                }
                            }
                        }
                    }
                    .padding(.top, look.s(8))
                    Spacer(minLength: look.s(24))
                    ForEach(LauncherPage.launcherPages) { page in
                        item(selected: model.page == page || (page == .settings && model.page == .storage), label: page.title) { model.page = page } content: {
                            Image(systemName: page.symbol).font(look.font(20, .semibold))
                                .frame(width: look.s(40), height: look.s(40))
                            Text(page.title.uppercased()).font(look.font(16, .heavy))
                        }
                    }
                    Text("BLOCKINTOUCH " + AppBuild.short.uppercased())
                        .font(look.font(12, .medium, design: .monospaced))
                        .foregroundStyle(look.muted).lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, look.s(14)).padding(.vertical, look.s(10))
                }
                .frame(minHeight: geometry.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: width)
        .background(look.sidebar.ignoresSafeArea())
        .overlay(alignment: .trailing) { Rectangle().fill(Color.black.opacity(0.45)).frame(width: 1).ignoresSafeArea() }
    }

    private var accountChip: some View {
        LauncherAccountMenu(portrait: look.s(46), background: look.sidebarItem)
    }

    private func item<Content: View>(selected: Bool, label: String, action: @escaping () -> Void,
                                     @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            HStack(spacing: look.s(12)) {
                content()
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? look.text : look.text.opacity(0.82))
            .padding(.horizontal, look.s(12))
            .frame(maxWidth: .infinity, minHeight: look.s(68), alignment: .leading)
            .background(selected ? look.sidebarSelected : look.sidebarItem)
            .overlay(alignment: .leading) { if selected { Rectangle().fill(look.classic ? look.mint : .white).frame(width: 5) } }
            .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(look.classic ? 0.08 : 0.4)).frame(height: 1) }
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Account

/// Who is playing, everywhere. One tap lists the saved accounts to switch to.
struct LauncherAccountMenu: View {
    let portrait: CGFloat
    let background: Color
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let account = model.accounts.selected
        Menu {
            ForEach(model.accounts.accounts) { item in
                let title = item.isOffline ? item.name + " (offline)" : item.name
                Button { model.accounts.use(item.id) } label: {
                    if item.id == account?.id {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
            Divider()
            if account == nil {
                Button { model.signIn() } label: { Label("Sign in with Microsoft", systemImage: "plus.circle") }
            }
            Button { model.page = .accounts } label: { Label("Manage accounts", systemImage: "person.2") }
        } label: {
            HStack(spacing: look.s(10)) {
                LauncherPortrait(name: account?.name ?? "?", skinURL: account?.skinURL, size: portrait)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account?.name ?? "Sign in").font(look.font(17, .bold)).lineLimit(1)
                    if account?.isOffline == true {
                        LauncherBadge(text: "Offline", symbol: "wifi.slash", tint: LauncherLook.sand)
                    } else {
                        Text(account?.gamertag ?? "Microsoft account")
                            .font(look.font(14)).foregroundStyle(look.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(look.font(14, .bold)).foregroundStyle(look.muted)
            }
            .foregroundStyle(look.text)
            .padding(look.s(10))
            .frame(minHeight: look.s(68))
            .background(background, in: RoundedRectangle(cornerRadius: look.radius(18, 4)))
        }
        .menuStyle(.button)
        .buttonStyle(ChunkyTileStyle())
        .accessibilityLabel("Account: " + (account?.name ?? "not signed in") + (account?.isOffline == true ? ", offline" : ""))
        .accessibilityHint("Switches the account used everywhere")
    }
}

// MARK: - iPad header

/// The game's name above its tabs; the selected tab is underlined in the theme colour.
struct LauncherHeader: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underline

    var body: some View {
        let tabs = model.page.isGameTab ? LauncherPage.tabs(for: model.edition) : [model.page]
        HStack(alignment: .bottom, spacing: look.s(10)) {
            VStack(alignment: .leading, spacing: look.s(4)) {
                Text(model.page.isGameTab ? "MINECRAFT: " + model.edition.title.uppercased() : "BLOCKINTOUCH")
                    .font(look.font(14, .heavy)).tracking(0.6)
                    .padding(.top, look.s(12))
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(tabs) { tab in tabButton(tab) }
                        }
                    }
                    .onAppear { scroll.scrollTo(model.page.id) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, -look.s(12))
            }
            Spacer(minLength: 0)
            HStack(spacing: look.s(10)) {
                OfflineBadge(short: look.contentWidth < 900)
                ThemeButton()
                NotificationButton()
            }
            .padding(.bottom, look.s(8))
        }
        .padding(.leading, look.s(28))
        .padding(.trailing, look.s(16))
        .background(look.header.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.45)).frame(height: 1) }
    }

    private func tabButton(_ tab: LauncherPage) -> some View {
        let selected = model.page == tab
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { model.page = tab }
        } label: {
            Text(tab.title)
                .font(look.font(20, selected ? .bold : .regular))
                .lineLimit(1).fixedSize()
                .foregroundStyle(selected ? look.text : look.text.opacity(0.68))
                .padding(.bottom, look.s(14))
                .overlay(alignment: .bottom) {
                    if selected {
                        Rectangle().fill(look.mint).frame(height: 5).matchedGeometryEffect(id: "tab", in: underline)
                    }
                }
                .padding(.horizontal, look.s(12))
                .frame(minHeight: look.s(60), alignment: .bottom)
                .contentShape(Rectangle())
        }
        .buttonStyle(ChunkyTileStyle())
        .id(tab.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - iPhone chrome

struct LauncherCompactHeader: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        // beside the title where there's room, else on its own line
        let inline = look.contentWidth >= 600
        VStack(spacing: look.s(8)) {
            row(account: inline)
            if !inline { LauncherAccountMenu(portrait: look.s(36), background: look.sidebarItem) }
        }
        .padding(.horizontal, look.s(12))
        .padding(.vertical, look.s(8))
        .background(look.header.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.45)).frame(height: 1) }
    }

    private func row(account: Bool) -> some View {
        HStack(spacing: look.s(10)) {
            if model.page.isGameTab {
                LauncherEditionSwitcher()
            } else {
                if [.settings, .activity, .storage].contains(model.page) {
                    Button { model.page = model.page == .storage ? .settings : .more } label: { ChunkyIcon(symbol: "chevron.left") }
                        .buttonStyle(ChunkyTileStyle()).accessibilityLabel("Back")
                }
                Text(model.page.title).font(look.font(24, .heavy)).lineLimit(1)
                Spacer(minLength: 0)
            }
            OfflineBadge(short: true)
            if account {
                LauncherAccountMenu(portrait: look.s(36), background: look.sidebarItem).frame(width: look.s(220))
            }
            NotificationButton()
        }
    }
}

struct LauncherEditionSwitcher: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: look.s(8)) {
            ForEach(GameEdition.allCases) { edition in
                ChunkyChoice(title: edition.launcherShortTitle, selected: model.edition == edition) { model.choose(edition) }
            }
        }
    }
}

private let compactPages: [LauncherPage] = [.play, .installations, .content, .accounts, .more]

/// The "More" entry stays lit on the pages it leads to.
private func isLit(_ item: LauncherPage, on page: LauncherPage) -> Bool {
    item == page || (item == .more && [.library, .mods, .builds, .horizon, .activity, .settings, .storage].contains(page))
}

private struct LauncherNavItem: View {
    let page: LauncherPage
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let selected = isLit(page, on: model.page)
        Button { model.page = page } label: {
            VStack(spacing: 4) {
                Image(systemName: page.symbol).font(look.font(22, .semibold))
                Text(page.shortTitle).font(look.font(13, .heavy)).lineLimit(1).minimumScaleFactor(0.6)
            }
            .foregroundStyle(selected ? look.mint : look.muted)
            .frame(maxWidth: .infinity, minHeight: look.s(60))
            .background(selected ? look.sidebarSelected : Color.clear,
                        in: RoundedRectangle(cornerRadius: look.radius(18, 4)))
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct LauncherTabBar: View {
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: look.s(4)) {
            ForEach(compactPages) { LauncherNavItem(page: $0) }
        }
        .padding(.horizontal, look.s(6)).padding(.top, look.s(6)).padding(.bottom, 2)
        .background(look.sidebar.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Color.black.opacity(0.45)).frame(height: 1) }
    }
}

struct LauncherRail: View {
    let width: CGFloat
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            VStack(spacing: look.s(4)) {
                ForEach(compactPages) { LauncherNavItem(page: $0) }
            }
            .padding(look.s(6))
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width)
        .background(look.sidebar.ignoresSafeArea())
    }
}

/// iPhone's list of the remaining pages.
struct MorePage: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            VStack(spacing: look.s(12)) {
                ForEach([LauncherPage.library, .mods, .builds, .horizon, .activity, .settings]) { page in
                    Button {
                        if page == .builds { model.edition = .bedrock }
                        if page == .horizon { model.edition = .java }
                        model.page = page
                    } label: {
                        HStack(spacing: look.s(14)) {
                            Image(systemName: page.symbol).font(look.font(24, .bold)).foregroundStyle(look.mint)
                                .frame(width: look.s(44))
                            Text(page.title).font(look.font(20, .heavy))
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(look.muted)
                        }
                        .padding(.horizontal, look.s(18))
                        .frame(minHeight: look.s(72))
                        .background(look.panel, in: RoundedRectangle(cornerRadius: look.radius(22)))
                        .overlay(RoundedRectangle(cornerRadius: look.radius(22)).strokeBorder(look.border))
                    }
                    .buttonStyle(ChunkyTileStyle())
                }
            }
            .padding(look.pagePadding)
        }
    }
}

// MARK: - Header buttons

/// The theme picker: the accent colour of buttons, tabs and highlights.
struct ThemeButton: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @State private var shown = false

    var body: some View {
        Button { shown = true } label: {
            ZStack {
                Circle().fill(look.button)
                LauncherAssetImage(file: LauncherArt.palette, pixel: true, fallback: "paintpalette.fill")
                    .frame(width: look.s(24), height: look.s(24))
                    .foregroundStyle(look.text)
            }
            .frame(width: look.s(56), height: look.s(56))
            .overlay(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 3).fill(look.accent.face)
                    .frame(width: look.s(17), height: look.s(17))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(look.header, lineWidth: 2))
            }
            .contentShape(Circle())
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityLabel("Theme")
        .accessibilityValue(look.accent.title)
        .popover(isPresented: $shown) {
            // scrolls on a short screen (iPhone in landscape)
            ViewThatFits(in: .vertical) {
                ThemePicker().padding(look.s(16))
                ScrollView { ThemePicker().padding(look.s(16)) }
            }
                .frame(width: look.s(340))
                .environmentObject(model)
                .environment(\.look, look)
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// Theme swatches and the classic look, used by the header button and Settings.
struct ThemePicker: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: look.s(10)) {
            ForEach(LauncherAccent.allCases) { accent in
                let selected = accent == look.accent
                Button { model.updateSettings { $0.theme = accent.rawValue } } label: {
                    HStack(spacing: look.s(14)) {
                        BlockBevel(accent: accent, bevel: 5, disabledFace: .gray)
                            .frame(width: look.s(40), height: look.s(40))
                        Text(accent.title).font(look.font(18, .bold))
                        Spacer()
                        if selected { Image(systemName: "checkmark").font(look.font(18, .heavy)).foregroundStyle(look.mint) }
                    }
                    .padding(.horizontal, look.s(12))
                    .frame(minHeight: look.s(58))
                    .background(look.text.opacity(selected ? 0.10 : 0.04), in: RoundedRectangle(cornerRadius: look.radius(16)))
                }
                .buttonStyle(ChunkyTileStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            ChunkyToggle(title: "Classic look", isOn: model.setting(\.classicLook))
        }
    }
}

struct NotificationButton: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look

    var body: some View {
        let unread = model.inbox.unreadCount
        Button { model.sheet = .notifications } label: {
            ZStack {
                Circle().fill(look.button)
                LauncherAssetImage(file: LauncherArt.bell, pixel: true, fallback: "bell.fill")
                    .frame(width: look.s(24), height: look.s(24))
                    .foregroundStyle(unread > 0 ? look.mint : look.text)
            }
            .frame(width: look.s(56), height: look.s(56))
            .overlay(alignment: .bottomTrailing) {
                if unread > 0 {
                    Text(unread > 9 ? "9+" : "\(unread)")
                        .font(look.font(13, .heavy)).monospacedDigit()
                        .foregroundStyle(look.classic ? look.onAccent : .black)
                        .padding(.horizontal, 5).frame(minWidth: look.s(22), minHeight: look.s(22))
                        .background(look.mint, in: Capsule())
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(ChunkyTileStyle())
        .accessibilityLabel("Notifications, \(unread) unread")
    }
}
