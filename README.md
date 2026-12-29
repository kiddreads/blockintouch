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
- **Java #2 — Classic (JVM)**: the Amethyst-iOS (GPL-3.0) path; needs JIT. Hands off to the Amethyst app.

Builds: every push to `main` builds an unsigned `Blockintouch.ipa` in GitHub Actions and publishes it as a
release. Install it with SideStore.

Not an official Minecraft product. Not approved by or associated with Mojang or Microsoft, or with the
Blockintosh project. You need your own Minecraft licences. Licensed AGPL-3.0 (see LICENSE); it reuses
Blockintosh UI code (AGPL-3.0).
