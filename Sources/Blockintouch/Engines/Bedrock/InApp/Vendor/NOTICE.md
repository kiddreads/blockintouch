# Vendored code (in-app Bedrock)

Blockintouch runs Minecraft for iOS inside itself with code taken from these projects. Each file
says where it came from; changes made for Blockintouch are marked "Blockintouch change".

## LiveContainer — AGPL-3.0 (same licence as Blockintouch)

https://github.com/LiveContainer/LiveContainer, commit 527ea7ec64b4a2ac9de4016cc7d20969a32e81f1.
Copyright © LiveContainer contributors. Licence: `LiveContainer/LICENSE`.

| Here | From |
| --- | --- |
| `LiveContainer/LCMachOUtils.{h,m}` | `LiveContainer/LCMachOUtils.{h,m}` (include paths) |
| `LiveContainer/utils.{h,m}`, `FoundationPrivate.h` | `LiveContainer/` (SecTask guarded for macOS checks) |
| `LiveContainer/dyld_bypass_validation.{h,m}` | `LiveContainer/` (globals defined once) |
| `LiveContainer/Tweaks/Dyld.m`, `Tweaks.h`, `mach_excServer.{c,h}` | `LiveContainer/Tweaks/` |
| `LiveContainer/Tweaks/NSUserDefaults.m`, `NSBundle+FixCydiaSubstrate.m` | `LiveContainer/Tweaks/` |
| `LiveContainer/Tweaks/SecItem.m` | `LiveContainer/Tweaks/` — Minecraft's keychain group per version (or shared), only when granted |
| `LiveContainer/Tweaks/NSFileManager+GuestHooks.m` | `LiveContainer/Tweaks/` — app groups in the container, no file I/O hook |
| `LiveContainer/codesign/CodeSigner.{h,m}` | `LiveContainerSwiftUI/codesign/CodeSigner.{h,m}` — `BTCodeSigner` |
| `LiveContainer/codesign/SecCodeSigner.h`, `SecStaticCode.h`, `CSCommon.h`, `AppleCerts.h` | `LiveContainerSwiftUI/codesign/` |
| `LiveContainer/codesign/PKCS12Parser.swift`, `PKCS12Crypto.swift` | `LiveContainerSwiftUI/codesign/` (adapted there from CodeSignKit, AGPL-3.0) |
| `LiveContainer/LCSharedUtils.h` | Blockintouch's own replacement |
| `../GuestBoot/BTGuestBoot.m` | Blockintouch's guest boot, adapted from `LiveContainer/LCBootstrap.m` |

Not taken: the app library and its UI, LiveProcess/multitasking, the share and launch extensions,
SideStore built in, the TweakLoader dylib (Blockintouch loads tweaks itself, only when some are on),
Dead10cc and WebKit-cookie fixes.

## litehook — MIT

https://github.com/LiveContainer/litehook, commit a7e9f599d7f0b3d77008ad62bf10cb10dab6eca9.
`litehook/litehook.{c,h}`, `dyld_cache_format.h`, `fixup-chains.h`. Licence: `litehook/LICENSE`.
`dyld_cache_format.h` and `fixup-chains.h` are Apple's (APSL), as shipped with litehook.
