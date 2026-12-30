# Vendored code (in-app Bedrock)

Blockintouch runs Minecraft for iOS inside itself with LiveContainer's own code, copied as is.
The few changes made for Blockintouch are marked "Blockintouch change" or "Blockintouch addition"
in the files and listed below.

## LiveContainer — AGPL-3.0 (same licence as Blockintouch)

https://github.com/LiveContainer/LiveContainer, release 3.8.0,
commit e370a92dfc03ce109ebce00ed4a7cfc64ad1c801. Copyright © LiveContainer contributors.
Licence: `LiveContainer/LICENSE` (AGPL-3.0; upstream's README still says Apache-2.0, the LICENSE
file is what applies, and either is compatible). The dyld bypass follows xpn's "Restoring Dyld
Memory Loading" and LinusHenze's CFastFind (MIT), as credited upstream. The folders keep
upstream's layout:

| Here (`LiveContainer/…`) | Upstream |
| --- | --- |
| `LiveContainer/` | `LiveContainer/` (LiveContainerShared: boot, dyld bypass, guest hooks, Mach-O utils), all but `main.c` |
| `TweakLoader/` | `TweakLoader/` (built as TweakLoader.dylib) |
| `ZSign/` | `ZSign/` (built as ZSign.dylib) |
| `TestJITLess/TestJITLess.m` | `TestJITLess/TestJITLess.m` (built as TestJITLess.dylib) |
| `LiveContainerSwiftUI/Utilities/LCUtils.{h,m}` | same path |
| `LiveContainerSwiftUI/Models/LCAppInfo.{h,m}` | same path |
| `Resources/Frameworks/CydiaSubstrate.framework` | same path (ElleKit, see below) |
| `litehook/` | the `litehook` submodule (see below) |

Blockintouch changes:

- `LiveContainer/LCBootstrap.m`: starts Blockintouch's launcher (`BlockintouchLauncherMain`) where
  LiveContainer loads LiveContainerSwiftUI; calls `BTSignInLogInit()` (Xbox sign-in notes) next to
  the SecItem hooks.
- `LiveContainer/Tweaks/SecItem.m`: Minecraft's keychain groups are Blockintouch's
  (`<team>.com.blockintouch.minecraft[.N]`); when a group isn't granted the game's items go to the
  app's default group instead of the hook standing aside; keychain errors are noted in the sign-in log.
- `LiveContainer/LCSharedUtils.m`: no "container in use" lock file without an app group.
- `LiveContainerSwiftUI/Utilities/LCUtils.{h,m}`: without multitasking (LiveProcess), IPA export and
  the `NSURL` category (Blockintouch's own code stays loaded in the game, so it would apply to it).
- `LiveContainerSwiftUI/Models/LCAppInfo.{h,m}`: without icon and web-clip generation.

Not taken (Blockintouch runs only Minecraft): the app library UI (LiveContainerSwiftUI's views),
installing other IPAs, LiveProcess/multitasking, the share and launch extensions, SideStore built in,
icons and web clips.

## ZSign — MIT, with parts from Feather (GPL-3.0)

`ZSign/` is LiveContainer's copy of zsign (https://github.com/zhlynn/zsign, MIT, © zhlynn) with
`Utils.{hpp,mm}` from Feather (https://github.com/khcrysalis/Feather, GPL-3.0, © samara).
GPL-3.0 code may be combined with AGPL-3.0 code (section 13 of both licences).

## OpenSSL — Apache-2.0

ZSign links OpenSSL, as built by https://github.com/krzyzanowskim/OpenSSL (revision
623c84da314e85363236507ca38a4bde65df21c3, the one LiveContainer 3.8.0 pins), fetched by Swift
Package Manager at build time. OpenSSL 3 is Apache-2.0, which is compatible with (A)GPL-3.0.

## ElleKit (CydiaSubstrate.framework) — BSD 3-clause

The CydiaSubstrate.framework LiveContainer ships is ElleKit (https://github.com/tealbathingsuit/ellekit),
© Évelyne Bélanger. Licence: `LiveContainer/Resources/Frameworks/CydiaSubstrate.framework/LICENSE`.

## litehook — MIT

https://github.com/LiveContainer/litehook, commit 8025e0c (LiveContainer 3.8.0's submodule):
`litehook/src`, `litehook/external/include`. Licence: `litehook/LICENSE`.
`dyld_cache_format.h` and `fixup-chains.h` are Apple's (APSL), as shipped with litehook.

## Blockintouch's own glue

`../GuestBoot/BTLiveContainer.{h,m}` (AGPL-3.0) wraps LiveContainer's functions for Blockintouch's
Swift code and writes the Xbox sign-in log (Documents/Logs/bedrock-signin.log).
