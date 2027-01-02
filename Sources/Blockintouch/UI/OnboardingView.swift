// First run, with the feel of Blockintosh's onboarding: welcome, sign in, choose an edition, then what's next.

import SwiftUI

private enum OnboardingStep: Int, CaseIterable {
    case welcome, signIn, edition, ready

    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .signIn: "Microsoft sign-in"
        case .edition: "Your edition"
        case .ready: "Ready to go"
        }
    }

    var subtitle: String {
        switch self {
        case .welcome: "What Blockintouch does."
        case .signIn: "Connect the account that owns Minecraft."
        case .edition: "Bedrock, or Java."
        case .ready: "Your next adventure starts here."
        }
    }
}

struct OnboardingView: View {
    @EnvironmentObject private var model: LauncherModel
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: OnboardingStep = .welcome

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 900 * look.scale
            ScrollView {
                VStack(alignment: .leading, spacing: look.s(24)) {
                    topBar
                    if wide {
                        HStack(alignment: .center, spacing: look.s(48)) {
                            introduction.frame(maxWidth: .infinity, alignment: .leading)
                            card.frame(width: look.s(480))
                        }
                    } else {
                        if !look.compact { introduction }
                        card
                    }
                    Button("Set up later") { model.finishOnboarding() }
                        .buttonStyle(.chunkySecondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(look.s(look.compact ? 16 : 40))
                .frame(maxWidth: 1220)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .center)
            }
        }
        .foregroundStyle(.white)
        .background {
            ZStack {
                LauncherKeyArt(file: step == .edition && model.edition == .java ? LauncherArt.javaKeyArt : LauncherArt.defaultBackground)
                Color.black.opacity(0.72)
            }
            .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        .environment(\.look, darkLook)
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.88), value: step)
    }

    /// Setup always sits on dark art.
    private var darkLook: LauncherLook {
        var copy = look
        copy.classic = false
        return copy
    }

    private var topBar: some View {
        HStack(spacing: look.s(12)) {
            LauncherAssetImage(file: LauncherArt.grassBlock).frame(width: look.s(40), height: look.s(40))
            Text("Blockintouch").font(look.font(24, .heavy))
            Spacer()
            if !look.compact {
                Text("LET’S GET YOU SET UP").font(look.font(14, .heavy)).tracking(1.8).opacity(0.8)
            }
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: look.s(22)) {
            HStack(spacing: 8) {
                Circle().fill(look.accent.text).frame(width: 9, height: 9)
                Text("MINECRAFT. MEET TOUCH.").font(look.font(14, .heavy)).tracking(2)
            }
            .foregroundStyle(look.accent.text)
            Text(step == .ready ? "Your world.\nIn your hands." : "A little setup.\nA lot of adventure.")
                .font(look.font(44, .heavy)).tracking(-1.2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: look.s(16)) {
                ForEach(OnboardingStep.allCases, id: \.rawValue) { item in
                    Button { step = item } label: {
                        HStack(spacing: look.s(14)) {
                            ZStack {
                                Circle().fill(item == step ? look.accent.text : Color.white.opacity(0.1))
                                if item.rawValue < step.rawValue {
                                    Image(systemName: "checkmark")
                                } else {
                                    Text("\(item.rawValue + 1)")
                                }
                            }
                            .font(look.font(17, .heavy, design: .monospaced))
                            .foregroundStyle(item == step ? .black : look.accent.text)
                            .frame(width: look.s(44), height: look.s(44))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(look.font(19, .bold)).opacity(item == step ? 1 : 0.65)
                                Text(item.subtitle).font(look.font(15)).opacity(0.7)
                            }
                        }
                        .frame(minHeight: look.s(56))
                    }
                    .buttonStyle(ChunkyTileStyle())
                    .accessibilityAddTraits(item == step ? .isSelected : [])
                }
            }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: look.s(18)) {
            HStack {
                Text("QUICK SETUP").font(look.font(14, .heavy)).tracking(1.7).opacity(0.7)
                Spacer()
                Text(String(format: "%02d / %02d", step.rawValue + 1, OnboardingStep.allCases.count))
                    .font(look.font(15, .bold, design: .monospaced)).foregroundStyle(look.accent.text)
            }
            switch step {
            case .welcome: welcome
            case .signIn: signIn
            case .edition: edition
            case .ready: ready
            }
            Button(primaryTitle) { primary() }
                .buttonStyle(.chunky(.primary, fill: true, height: 76))
            if step != .welcome {
                HStack(spacing: look.s(10)) {
                    Button("Back") { step = OnboardingStep(rawValue: step.rawValue - 1) ?? .welcome }
                        .buttonStyle(.chunky(.secondary, fill: true))
                    if step == .signIn && model.accounts.selected == nil {
                        Button("Skip") { step = .edition }.buttonStyle(.chunky(.secondary, fill: true))
                    }
                }
            }
            HStack(spacing: 8) {
                ForEach(OnboardingStep.allCases, id: \.rawValue) { item in
                    Capsule().fill(item.rawValue <= step.rawValue ? look.accent.text : Color.white.opacity(0.14)).frame(height: 6)
                }
            }
            .accessibilityHidden(true)
        }
        .padding(look.s(24))
        .background(Color(red: 0.118, green: 0.118, blue: 0.122), in: RoundedRectangle(cornerRadius: 26))
        .padding(8)
        .background(Color(red: 0.149, green: 0.149, blue: 0.153), in: RoundedRectangle(cornerRadius: 32))
        .overlay(RoundedRectangle(cornerRadius: 32).strokeBorder(Color.white.opacity(0.1)))
    }

    @ViewBuilder private var welcome: some View {
        LauncherAssetImage(file: LauncherArt.grassBlock).frame(width: look.s(96), height: look.s(96))
        Text("Welcome to Blockintouch.").font(look.font(30, .heavy))
        LauncherNote("One big, friendly launcher for Minecraft on your iPad and iPhone. You bring your own copy; we handle the rest.")
        Label(BedrockRuntime.shared.runsInApp ? "Bedrock: your Minecraft for iOS, played right in Blockintouch"
                                              : "Bedrock: your Minecraft for iOS, played through LiveContainer",
              systemImage: "shippingbox.fill").font(look.font(17, .semibold))
        Label("Java: native with Horizon, or every version with Geode", systemImage: "bolt.fill").font(look.font(17, .semibold))
    }

    @ViewBuilder private var signIn: some View {
        if let account = model.accounts.selected {
            LauncherPortrait(name: account.name, skinURL: account.skinURL, size: look.s(80))
            Text(account.isOffline ? "Playing offline." : "You’re signed in.").font(look.font(30, .heavy))
            LauncherNote(account.name + (account.isOffline ? " is an offline account: singleplayer and LAN."
                : account.ownsJava ? " owns Java Edition." : " doesn’t own Java Edition. Bedrock is unaffected."))
        } else {
            Text("Sign in to Microsoft.").font(look.font(30, .heavy))
            LauncherNote("Needed for Java Edition. Use the account that owns Minecraft.")
            LauncherStep(number: 1, title: "Get a code", detail: "It appears large on this screen.")
            LauncherStep(number: 2, title: "Enter it at microsoft.com/link", detail: "In the browser, here or on another device.")
            LauncherStep(number: 3, title: "Come back", detail: "We finish on our own.")
        }
    }

    @ViewBuilder private var edition: some View {
        Text("What do you play?").font(look.font(30, .heavy))
        LauncherNote("You can switch any time.")
        ForEach(GameEdition.allCases) { item in
            let selected = model.edition == item
            Button { model.edition = item } label: {
                ZStack(alignment: .bottomLeading) {
                    LauncherKeyArt(file: item == .bedrock ? LauncherArt.iosKeyArt : LauncherArt.javaKeyArt)
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                    HStack {
                        Text(item.title).font(look.font(22, .heavy))
                        Spacer()
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(look.font(28, .bold))
                    }
                    .padding(look.s(14))
                }
                .frame(height: look.s(120))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? look.accent.text : .clear, lineWidth: 4))
            }
            .buttonStyle(ChunkyTileStyle())
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    @ViewBuilder private var ready: some View {
        Text("Let’s make some worlds.").font(look.font(30, .heavy))
        if model.edition == .bedrock {
            LauncherStep(number: 1, title: "Import your Minecraft IPA", detail: "A decrypted copy you own.")
            if BedrockRuntime.shared.runsInApp {
                LauncherStep(number: 2, title: "Get your certificate", detail: "From SideStore, in Bedrock Builds. It signs Minecraft for this iPad.")
                LauncherStep(number: 3, title: "Press Play", detail: "Minecraft opens inside Blockintouch. To come back, close it from the app switcher and open Blockintouch again.")
            } else {
                LauncherStep(number: 2, title: "Install it in LiveContainer", detail: "Share it from Bedrock Builds, then confirm its name.")
                LauncherStep(number: 3, title: "Press Play", detail: "Minecraft opens in LiveContainer.")
            }
        } else {
            LauncherStep(number: 1, title: "Download in Versions",
                         detail: "Minecraft \(HorizonResources.minecraftVersion), downloaded right on this device.")
            LauncherStep(number: 2, title: "Pick an installation", detail: "One is made when you press Play in Versions.")
            LauncherStep(number: 3, title: "Press Play", detail: EmbeddedGeode.included ? "No JIT needed. Geode plays every other version and mod loaders, with JIT."
                                                                    : EmbeddedJava.active ? "No JIT needed. Classic Java (built in, needs JIT) is there too."
                                                                    : "No JIT needed. Classic Java, through Amethyst, is there too.")
        }
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: "GET STARTED"
        case .signIn: model.accounts.selected == nil ? "SIGN IN WITH MICROSOFT" : "CONTINUE"
        case .edition: "CONTINUE"
        case .ready: model.edition == .bedrock ? "OPEN BEDROCK BUILDS" : "OPEN VERSIONS"
        }
    }

    private func primary() {
        switch step {
        case .welcome: step = .signIn
        case .signIn:
            if model.accounts.selected == nil { model.signIn() } else { step = .edition }
        case .edition: step = .ready
        case .ready:
            model.page = model.edition == .bedrock ? .builds : .library
            model.finishOnboarding()
        }
    }
}
