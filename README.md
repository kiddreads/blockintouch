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
- **Java #2 — Geode**: a **modified version of [Crystall](https://github.com/Nichtpio1/crystall-ios)**
  (GPL-3.0 with additional terms) built into the app (`tools/crystall`). Geode is **not the original Crystall and is
  not endorsed by its author**. The original Java game in every version, 26.x included, with Fabric, Quilt, NeoForge,
  Forge or OptiFine, drawn with Metal or an OpenGL renderer. It uses Blockintouch's Microsoft account (one that owns Java Edition;
  no offline accounts), the same worlds and mods folder as Classic Java, and the same downloaded game files. Needs JIT;
  1.17 to 1.21.11 can also run without it, slowly. From 26.4 on only Crystall Metal can draw the world on iOS: Sodium,
  Iris and mods that need them are set aside (never deleted) after asking, and shader packs don't work there yet.
  Crystall's crash reports, update check and PC link are off. An installation can switch on the **Geode shader**,
  based on the Crystall shader ([which versions](tools/crystall/README.md#geode-shader)).
- **Java #3 — Classic (JVM)**: Amethyst-iOS (AngelAuraMC/Amethyst-iOS, GPL-3.0) built into the app
  (`tools/amethyst/build.sh`): its launcher core, OpenJDK 8/17/21/25 for iOS, LWJGL3, renderers
  (MobileGlues, gl4es, ANGLE, MoltenVK/Zink) and touch/controller/keyboard input. Mojang versions up to 1.21.11,
  the same mod loaders (below); Modrinth modpacks through Amethyst's own launcher. Needs JIT: Blockintouch turns
  it on by itself (Settings → JIT: a pairing file, made on the iPad on iPadOS 27 or imported, and LocalDevVPN; chips without TXM), else through
  StikDebug or SideStore. Beta, off by default (Classic Java setup); otherwise it hands off to the Amethyst app.
  Amethyst's GPL-3.0 code is combined with Blockintouch under AGPL-3.0 section 13; its licence and
  third-party notices ship in the app (`Amethyst-LICENSE.txt`, `Amethyst-NOTICE.txt`).
- **Java — Flame**: the separate [FlameLauncher BT](https://github.com/kiddreads/FlameLauncher/releases/tag/bt-1) app.
  **Based on FlameLauncher for iOS by Donghyun Yang and contributors, AGPL-3.0**; it is a modified version, not the
  original, and not endorsed by them. Play opens it with the installation's Minecraft version, mod loader and JIT or
  interpreter choice (no JIT, much slower, up to 1.21.11), through the `flamelauncherbt://` links in its
  `docs/LAUNCH-CONTRACT.md`. It signs in by itself (Blockintouch passes it no account or token) and keeps its own
  worlds, mods, controls and settings; the version has to be installed in it first. Also works when Flame is inside
  LiveContainer (type its folder names in Flame setup).
- **Mod loaders** (Geode and Classic Java): Fabric, Quilt, Forge from 1.6.4, NeoForge from 1.20.2 and OptiFine, with
  a choice of the exact version. Forge up to 1.12.2 is put in place directly; newer Forge and NeoForge run their own
  installer in the engine's Java window, after which the app has to be opened again. OptiFine may not be
  redistributed: you download it from optifine.net inside the app (or choose a jar you have).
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

## Credits for Geode

Geode is Crystall's work: [Crystall](https://github.com/Nichtpio1/crystall-ios) and
[Crystall Metal](https://github.com/Nichtpio1/crystall-metal) by Nichtpio1, which grew out of
[Amethyst-iOS](https://github.com/AngelAuraMC/Amethyst-iOS), PojavLauncher and zhuowei's
[Boardwalk](https://github.com/zhuowei/Boardwalk). What Blockintouch changes, and how to take a new Crystall version,
is in [tools/crystall/README.md](tools/crystall/README.md). Only one of Geode and Classic Java can be loaded until
Blockintouch is opened again.

Third-party notices for the built-in JIT enabler (idevice, StikDebug, PocketJ Launcher, SideStore) and for Geode are in NOTICE.md.
