# Blockintouch

A touch-first iPadOS / iOS launcher for Minecraft that follows the ideas of the macOS launcher
Blockintosh: profiles, builds, worlds and content, accounts, rebuilt with a chunky touch UI.

- **Bedrock**: your own Minecraft for iOS `.ipa`, imported and run inside Blockintouch (with code borrowed
  from LiveContainer and litehook). It needs your signing certificate (from SideStore or a `.p12` file), or
  JIT on iOS 25 and earlier. Opening builds in LiveContainer instead is an optional fallback.
- **Java #1 — Horizon**: Minecraft Java 26.4.1 rewritten natively in Rust (horizon-rust/horizon, LGPL-3.0),
  built for `aarch64-apple-ios` in CI and loaded in-process. Sign in with the account that owns Java
  Edition and use **Download** in Versions: the game comes from Mojang and is prepared on the device,
  no computer needed.
  Importing an already prepared resources folder or zip stays available as an advanced option.
  Without internet, singleplayer works with the profile saved at the last sign-in.
  **Power saver** (Horizon Setup → Horizon Settings): Auto (only with Low Power Mode or a hot iPad),
  Off, Balanced or Max; the player's own options come back when it is off. For Bedrock there is
  `BatterySaver.dylib` ([tweaks](tweaks/bedrock/README.md)).
- **Java #2 — Classic (JVM)**: Amethyst-iOS (AngelAuraMC/Amethyst-iOS, GPL-3.0) built into the app
  (`tools/amethyst/build.sh`): its launcher core, OpenJDK 8/17/21/25 for iOS, LWJGL3, renderers
  (MobileGlues, gl4es, ANGLE, MoltenVK/Zink) and touch/controller/keyboard input. Any Mojang version,
  Fabric and Quilt; Forge and Modrinth modpacks through Amethyst's own launcher. Needs JIT: Blockintouch turns
  it on by itself (Settings → JIT: a pairing file, made on the iPad on iPadOS 27 or imported, and LocalDevVPN; chips without TXM), else through
  StikDebug or SideStore. Beta, off by default (Classic Java setup); otherwise it hands off to the Amethyst app.
  Amethyst's GPL-3.0 code is combined with Blockintouch under AGPL-3.0 section 13; its licence and
  third-party notices ship in the app (`Amethyst-LICENSE.txt`, `Amethyst-NOTICE.txt`).
- **Java (Web)**: an Eaglercraft client that you import yourself (offline `.html`, or a zip or folder),
  run full screen by WebKit, so no JIT is needed. Blockintouch ships and downloads no game code. See below.

Builds: every push to `main` builds an unsigned `Blockintouch.ipa` in GitHub Actions and publishes it as a
release. Install it with SideStore.

Not an official Minecraft product. Not approved by or associated with Mojang or Microsoft, or with the
Blockintosh project. You need your own Minecraft licences. Licensed AGPL-3.0 (see LICENSE); it reuses
Blockintosh UI code (AGPL-3.0).

## Devices

Any iPhone or iPad with iOS or iPadOS 17 or later can try it. We recommend at least 3 GB of memory and an iPhone 15 or
newer, or an iPad with an A16, A17 Pro or M1 and later. Below that the app says so once and still lets you play. Some
features need more: making a pairing file on the device needs iOS 27, and built-in JIT needs iOS 17.4.

## Java (Web)

- **Your file only.** Import your own build in Versions. Its own loader runs unmodified; large built-in
  assets are decoded once at import.
- **How it runs.** The build is served from `127.0.0.1` with COOP/COEP headers (WebKit ignores those on
  custom URL schemes). Each installation has its own WebKit data store for worlds and settings.
- **Controls.** Blockintouch's touch layouts drawn in the page, controllers, keyboard and mouse.
- **Account.** The name and skin of the Blockintouch account. Tokens never reach the page.
- **Servers.** `ws://` / `wss://` Eaglercraft servers directly. Normal Java 1.8 and 1.12.2 servers through
  a relay inside the app, which does the Microsoft online-mode login in Swift.
- **Saves.** Export and import as `.btsave` files; a backup is kept when you leave the game.

Code: `Sources/Blockintouch/Engines/Web/` and `Resources/web-*.js`.

Third-party notices for the built-in JIT enabler (idevice, StikDebug, PocketJ Launcher, SideStore) are in NOTICE.md.
