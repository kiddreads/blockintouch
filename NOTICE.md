# Notices

Blockintouch is free software under the GNU AGPL-3.0 (see LICENSE). It includes or is built
with the following third-party work.

## Built-in JIT enabler (JITKit/, Sources/Blockintouch/JIT/)

### idevice — MIT
JITKit links jkcoxson/idevice (https://github.com/jkcoxson/idevice), pinned in
JITKit/Cargo.toml, and follows the tunnel code in its `ffi` crate.

    Copyright 2026 Jackson Coxson

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

### StikDebug — AGPL-3.0
Parts of the JIT flow are adapted from StikDebug (formerly StikJIT,
https://github.com/StephenDev0/StikDebug, AGPL-3.0), compatible with Blockintouch's own
licence: the TXM device rule, the RemotePairing port lookup over Bonjour, the Developer Disk
Image choice (personalized or cryptex) and its download source, and the `enable-jit` link with
its script. When a debugger has to stay attached, StikDebug runs Amethyst's `UniversalJIT26.js`
(shipped with the embedded Java). The code memory test (JITCodeMemory.c) maps memory as the
mirrored code cache of Amethyst's Java does
(https://github.com/AngelAuraMC/angelauramc-openjdk-build).

On-device pairing (JITKit/src/pair.rs, idevice's `PairableHost`) offers pinless pairing as
StikDebug does, and the debugger loop (JITKit/src/serve.rs) implements the protocol of
StikDebug's `universal.js`.

### PocketJ Launcher — GPL-3.0
How Blockintouch waits for a pairing while Settings is in front (Sources/Blockintouch/JIT/
PairingHost.swift: silent audio and a background task, browsing to bring up the Local Network
question, the code in a notification) follows PocketJPairingHost.m of PocketJ Launcher
(https://github.com/EricoEC/PocketJLauncher, GPL-3.0), combined here under section 13 of the
GNU GPL and AGPL.

### SideStore — AGPL-3.0
The pairing-file export link (`sidestore://pairing?urlName=…`) follows SideStore's
ExportPairingFileHandler (https://github.com/SideStore/SideStore).

### Developer Disk Image
Downloaded on demand from https://github.com/doronz88/DeveloperDiskImage. It is Apple's and is
not shipped with Blockintouch.

## Minecraft in Blockintouch (Sources/Blockintouch/Engines/Bedrock/InApp/Vendor)

Minecraft runs inside Blockintouch with LiveContainer's own code, copied from LiveContainer 3.8.0
(https://github.com/LiveContainer/LiveContainer, AGPL-3.0). It comes with litehook (MIT), ZSign
(MIT, with Feather's GPL-3.0 utilities), OpenSSL (Apache-2.0, fetched at build time) and ElleKit's
CydiaSubstrate.framework (BSD 3-clause). Details, licences and every change made for Blockintouch:
`Sources/Blockintouch/Engines/Bedrock/InApp/Vendor/NOTICE.md`. No Minecraft files are included:
you import your own copy.
