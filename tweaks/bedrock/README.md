# Minecraft Bedrock tweaks (iOS)

Small dylibs for your own Minecraft for iOS (`com.mojang.minecraftpe`), run in
[LiveContainer](https://github.com/LiveContainer/LiveContainer) or Blockintouch. They only use
Objective-C method swizzling on system classes: no JIT, no code patching, no CydiaSubstrate, no
reading or changing game memory. They do nothing in any other app.

**Status:** built by CI and smoke-tested under Mac Catalyst (`make test`). Not yet tested on an iPad or
iPhone, or against Minecraft itself.

No cheats: nothing touches multiplayer logic, Marketplace content, or Xbox / Mojang checks.

## Which file

Install **`MinecraftEssentials.dylib`** (everything, with switches), *or* pick singles. A single next to
Essentials does no harm: it just switches that feature on.

| File | What it does |
| --- | --- |
| `Hz120.dylib` | Display links ask for the screen maximum (ProMotion); frame pacing |
| `NoDim.dylib` | Screen stays awake |
| `FullScreen.dylib` | No status bar, home indicator auto-hides, edge swipes need a second swipe |
| `Input.dylib` | Prefers pointer lock for a mouse (iPad). Keyboard, mouse and controller input pass through untouched |
| `Audio.dylib` | Game sound mixes with (or ducks) your music instead of stopping it |
| `Thermal.dylib` | Marks play as latency-critical activity and logs thermal state / Low Power Mode |
| `ShareWorlds.dylib` | Three-finger double tap: share a world as `.mcworld` |
| `Performance.dylib` | Lower render scale (85 % on its own) for more FPS |
| `TouchPlus.dylib` | Placeable touch buttons, low-latency touch, sensitivity curve, dead zone, layout presets |
| `AutoTap.dylib` | Slow auto tap button for AFK farms (at most 6 per second) |
| `PvP.dylib` | Crosshair, FPS, CPS, keystrokes / mouse / controller display (display only) |
| `HUD.dylib` | FPS, memory, thermal state |
| `BatterySaver.dylib` | 60 fps at most, 30 when nothing is being done, optional 90 % render scale |

Downloads: the `bedrock-tweaks-N` releases of this repository (highest N).

## If Minecraft crashes

1. **Delete the dylibs from earlier releases** before adding new ones. `bedrock-tweaks-1`'s `Audio.dylib`
   and `MinecraftEssentials.dylib` crash at launch, and old copies skip safe mode. Keep one copy of each:
   not both in `global` and in Minecraft's own folder.
2. **Safe mode** (release 4 on): if Minecraft closed within 15 seconds of starting, the next launch
   installs nothing and says so. The launch after that tries the tweaks again.
3. Send the logs from Minecraft's `Documents` folder: `BedrockTweaks.crash.log` (the launch that died,
   written by the safe-mode launch) and `BedrockTweaks.log`. Each line is written as it happens, so the
   last `installing` without a `step finished`, or the last `applying`, points at the culprit.

"Failed to load tweaks ... code signature invalid" is not a crash in the tweak: sign it (below).

## Install in LiveContainer

iOS refuses an unsigned tweak (`dlopen ... code signature invalid`), so LiveContainer has to sign the
dylibs with **your** certificate. Without one it neither signs them nor shows the sign button.

1. **Settings** tab → **JIT-Less** → **Import Certificate From SideStore** (or *From AltStore*; without
   either, **Import Certificate** and pick your `.p12`). *Refresh Certificate from SideStore* means it is
   already there. **JIT-Less Mode Diagnose** checks it.
2. **Tweaks** tab → **+** → **New folder** (say `Minecraft`) → open it → delete older copies of these
   dylibs → **+** → **Import Tweak** and pick the dylibs.
3. **Still in that folder, tap the sign button** (the signature icon at the top right). No button means no
   certificate (step 1). It signs only the folder on screen, not folders inside it.
4. Long-press Minecraft → **Settings** → **Tweak Folder** → `Minecraft`. Leave **Don't Inject
   TweakLoader** off.
5. Start Minecraft.

**Sign again after every update**, and after the certificate is refreshed or replaced: open the folder
and tap the sign button.

To load them without picking a folder, use the global folder: on LiveContainer **3.8.0 and older** that
is the top level of the Tweaks tab; on **newer nightly builds** it is a folder named `global` inside it
(`Tweaks/global/`). Global tweaks are injected into every guest app; these switch themselves off outside
Minecraft. Global tweaks need signing too: open the folder they are in and tap the sign button.

## Install in Blockintouch

**Builds** → *Tweaks for every version* (or *Tweaks for this version*) → **Add a tweak** → pick the
dylibs, or a `.zip` of them. They are signed with your certificate on import and checked again before each
launch (one that can't be signed is left out, and Blockintouch says which). Keep **Load tweaks** on in
the version's Minecraft settings; **Play without tweaks** is the way out if something misbehaves.

## Battery saver

While it is saving:

- **60 fps** at most (half the frames of a ProMotion screen).
- **30 fps** after 20 s without touches, keys, mouse or controller (`batterySaverIdleSeconds`; AFK, menus,
  reading chat), and while Minecraft isn't in front; 10 in the background. Any input restores 60 at once.
  A held button, key or stick counts as input. It cannot tell a still picture from a moving one: idle is
  what it goes by.
- 30 fps while the device is critically hot.
- Sound and networking are not touched.

`batterySaver` is `auto` in Essentials (saving only while iOS Low Power Mode is on or the device is
running hot) and `on` with `BatterySaver.dylib`; **Features** in Essentials switches it. The 90 % render
scale (`batterySaverScale`) is off by default; when set, it applies from launch whenever the saver isn't
`off`.

**With Hz120 or Performance:** BatterySaver wins on the frame limit: while it is saving, `frameRate` can't
go above its limit (a lower `frameRate`, such as `stable30`, still applies). With two render scales, the
lower one applies. Use dylibs from the same release: an older `Hz120.dylib` doesn't step aside.

## Using them

- **Four-finger tap** (Essentials, TouchPlus, AutoTap): edit mode. Drag buttons; select one and drag its
  yellow **⌖** onto the game's own button (the starting positions are guesses); resize, fade, delete,
  add; save and load presets. In Essentials, **Features** switches features on and off (applies at the
  next launch).
- **Touch buttons** (Essentials, TouchPlus): on screen are Sneak, Sprint, Jump, Attack, Use, Up and Down
  (flying) and Inv. **More** shows Drop, Chat, Pause, Emote and View (perspective), and closes again once
  one of them has been used. Drop is Bedrock's own way of dropping, holding a hotbar slot: put its **⌖**
  on a slot and hold the button. View only works if your version of the game shows a perspective button
  to aim it at. In edit mode, **To More** / **Out of More** moves the selected button.
- **Sneak:** by default it is held while you press, and a double tap latches it on or off. In toggle
  mode one tap holds it and the next lets go. Select Sneak in edit mode and tap **Sneak: toggle** /
  **Sneak: hold** to change it (at once).
- **Sprint:** moving stays with Minecraft's own joystick or d-pad, which the tweak can't see, so Sprint
  is a button with a lock: tap to hold the game's sprint, tap again to let go. **Lock: off** (select
  Sprint in edit mode) holds it only while pressed.
- A held or latched button holds the game's button; what the game does with that is up to its own
  control settings.
- **Layouts from older versions** load as they were; the controls they lack are added once, inside More.
- **Three-finger double tap** (Essentials, ShareWorlds): share a world. Save & Quit first.
- **AFK button:** tap to start or stop; long-press for 3 / 4 / 6 per second or a custom speed,
  tap or hold, attack or use target, auto-stop timer. A red banner shows while it runs. It stops when
  Minecraft leaves the foreground. Attack and use targets start at the screen centre.

**AutoTap and servers:** many servers forbid auto clickers and AFK farming at any speed, and can act
against your account. The ±10 % timing jitter doesn't change that. Use it in your own worlds or where it
is allowed.

## Settings

Read at launch from `Documents/BedrockTweaks.plist` in Minecraft's data container
([example](BedrockTweaks.plist)), then from `NSUserDefaults` keys `BTTweaks.<key>`, then the default.

- LiveContainer: the container is under *Files → LiveContainer → Data → Application*.
- Blockintouch: the container isn't visible in Files. Use **Features** in Essentials; a Blockintouch
  settings screen can write the same plist to `<container>/Documents/BedrockTweaks.plist`.

Button layouts and presets are in `Documents/BedrockControls.plist`; the log of the last launch is
`Documents/BedrockTweaks.log`, and of the last one that crashed early `BedrockTweaks.crash.log`.
(`BedrockTweaks.launching` is the marker safe mode goes by.)

"Default" is for Essentials. A feature's own dylib turns that feature on by default.

| Key | Default | Values |
| --- | --- | --- |
| `enabled` | true | false switches every tweak off |
| `hz120` | true | |
| `frameRate` | `max` | `max`, `120`, `90`, `60`, `stable90`, `stable60` |
| `hotFrameRate` | 0 | rate to drop to when the device is hot (serious / critical); 0 = don't |
| `renderScale` | 100 (`Performance.dylib` 85) | 50–100 %; presets 100, 85, 75, 60 |
| `noDimming` | true | |
| `fullScreen` | true | |
| `input` | true | |
| `pointerLock` | `auto` | `auto` (only if the game doesn't decide itself), `always`, `off` |
| `audio` | true | |
| `audioMode` | `mix` | `mix`, `duck` (plays even with the silent switch on), `solo` (stops other audio), `game` |
| `thermal` | true | |
| `batterySaver` | `auto` (`BatterySaver` `on`) | `auto`, `on`, `off` |
| `batterySaverIdleSeconds` | 20 | seconds without input before 30 fps; 0 = never |
| `batterySaverScale` | 100 | 90 renders 90 % of native resolution |
| `shareWorlds` | true | |
| `lowLatencyTouch` | true | |
| `touchSensitivity` | 1 | 0.2–3 |
| `touchCurve` | 1 | 0.5–2; above 1 slows small drags and speeds fast ones |
| `touchDeadZone` | 0 | 0–40 points |
| `touchCurveArea` | `right` | `right`, `left`, `all` |
| `touchControls` | false (`TouchPlus` true) | |
| `sneakMode` | `hold` | `hold` (held while pressed, double tap latches), `toggle` (tap on, tap off) |
| `sprintLock` | true | true: tap toggles sprint; false: held while pressed |
| `haptics` | true | iPhone only (iPads have no Taptic Engine) |
| `autoTap` | false (`AutoTap` true) | |
| `autoTapCPS` | 3 | 0.1–6 |
| `autoTapAction` | `tap` | `tap`, `hold` |
| `autoTapMode` | `attack` | `attack`, `use` (which saved target it taps) |
| `autoTapStopMinutes` | 0 | 0 = never |
| `crosshair` | false (`PvP` true) | |
| `crosshairStyle` | `cross` | `cross`, `dot`, `circle`, `crossdot` |
| `crosshairColor` | `ffffff` | RRGGBB |
| `crosshairSize` / `crosshairThickness` | 18 / 2 | points |
| `fpsCounter`, `cps`, `keystrokes` | false (`PvP` true) | |
| `showTouches` | false | |
| `hud` | false (`HUD` true) | |
| `log` | true | |
| `safeMode` | true | false = never skip the tweaks after an early crash |

## Limits, and what was left out

- Nothing runs per frame, with three exceptions that exist only while switched on: an FPS readout counts
  each presented frame (one atomic increment), the sensitivity curve adds a little per touch event, and the
  battery saver checks each frame a game thread asks for against its limit (one atomic read while it
  isn't limiting). Its idle check is a 1 s timer.
- iOS can't go above the screen's refresh rate, has no 90 Hz ProMotion step (90 usually becomes 80), and
  still throttles for heat and Low Power Mode. Set Minecraft's own frame-rate option high as well.
- Lower render scale depends on how the game sizes its Metal view. If taps land wrong or the picture is
  cut off, use 100.
- Synthetic button touches go to the view under the target point. If a Minecraft update reads touches
  some other way, the buttons and auto tap may not register.
- **High-performance GPU:** iOS offers apps no such switch (the Metal ones are macOS only).
- **Memory-warning and background handlers:** left alone; blocking them gets the game killed.
- **Skipping intro / splash:** the splash is drawn by the game engine; there is nothing safe to hook.
- **Hit haptics:** no signal outside game memory says a hit landed.
- **Exposing worlds in Files:** that needs keys in the host's Info.plist, so Share worlds exports a copy.

## Build

`make` (Xcode's iOS SDK; arm64, iOS 15+) writes `build/ios/*.dylib`. `make test` builds for Mac
Catalyst and runs the smoke test on an arm64 Mac. CI (`.github/workflows/bedrock-tweaks.yml`) does both;
a push to `main` or a `bedrock-tweaks-N` tag publishes a pre-release that is never marked *Latest*.

Licensed AGPL-3.0, like the rest of Blockintouch.
