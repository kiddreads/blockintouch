#!/bin/sh
# Builds the tweaks for Mac Catalyst and runs the smoke test. Needs an arm64 Mac.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
make -C "$root" PLATFORM=catalyst >/dev/null
sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx clang -target arm64-apple-ios15.0-macabi -isysroot "$sdk" \
    -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" -L"$sdk/System/iOSSupport/usr/lib" \
    -fobjc-arc -framework Foundation -framework UIKit -framework QuartzCore -framework AVFoundation \
    -framework CoreGraphics -o "$work/minecraftpe" "$here/smoke.m"

status=0
run() {
    home="$work/home"
    rm -rf "$home"
    mkdir -p "$home/Documents" "$work/tmp"
    cat > "$home/Documents/BedrockTweaks.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>frameRate</key><string>stable30</string>
<key>renderScale</key><integer>75</integer>
<key>touchControls</key><true/>
<key>autoTap</key><true/>
<key>autoTapCPS</key><integer>50</integer>
<key>autoTapTarget</key><string>crosshair</string>
<key>hud</key><true/>
<key>crosshair</key><true/>
</dict></plist>
PLIST
    echo "== $1"
    if [ "$1" = "safe mode" ]; then
        : > "$home/Documents/BedrockTweaks.launching"
        echo "from the launch that died" > "$home/Documents/BedrockTweaks.log"
    fi
    shift
    HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$work/tmp" "$work/minecraftpe" "$@" 2>"$work/stderr" || {
        status=1
        tail -20 "$work/stderr"
    }
}
b="$root/build/catalyst"
run "Minecraft Essentials" "$b/MinecraftEssentials.dylib"
singles=""
for name in Hz120 NoDim FullScreen Input Audio Thermal ShareWorlds Performance HUD PvP TouchPlus AutoTap BatterySaver LowLatency; do
    singles="$singles $b/$name.dylib"
done
# the build folder's path has no spaces to split on
run "single tweaks together" $singles
run "Essentials and every single tweak" "$b/MinecraftEssentials.dylib" $singles
run "safe mode" --safe "$b/MinecraftEssentials.dylib" $singles

cat > "$work/saver.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>batterySaverIdleSeconds</key><integer>2</integer>
</dict></plist>
PLIST
# Hz120 loaded before and after: the saver wins either way
for order in "Hz120 BatterySaver" "BatterySaver Hz120" "MinecraftEssentials BatterySaver"; do
    rm -rf "$work/home"
    mkdir -p "$work/home/Documents"
    cp "$work/saver.plist" "$work/home/Documents/BedrockTweaks.plist"
    echo "== battery saver: $order"
    set -- $order
    BT_SMOKE_SAVER=1 HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp" \
        "$work/minecraftpe" "$b/$1.dylib" "$b/$2.dylib" 2>"$work/stderr" || {
        status=1
        tail -20 "$work/stderr"
    }
done

# the same taps with a real application underneath (opens a small window for a few seconds)
app="$work/Game.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.bedrocktweaks.touchtest</string>
<key>CFBundleExecutable</key><string>minecraftpe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
xcrun --sdk macosx clang -target arm64-apple-ios15.0-macabi -isysroot "$sdk" \
    -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" -L"$sdk/System/iOSSupport/usr/lib" \
    -fobjc-arc -framework Foundation -framework UIKit -framework QuartzCore \
    -o "$app/Contents/MacOS/minecraftpe" "$here/app.m" "$root/src/Touch.m"
codesign --force --sign - "$app" 2>/dev/null
run_app() {
    home="$work/home"
    rm -rf "$home"
    mkdir -p "$home/Documents"
    cat > "$home/Documents/BedrockTweaks.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>touchControls</key><true/>
<key>autoTap</key><true/>
<key>autoTapCPS</key><integer>50</integer>
<key>autoTapTarget</key><string>crosshair</string>
</dict></plist>
PLIST
    echo "== $1"
    shift
    out=$(HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$work/tmp" "$app/Contents/MacOS/minecraftpe" "$@" 2>"$work/stderr") && ok=0 || ok=$?
    printf '%s\n' "$out"
    if [ $ok -ne 0 ]; then
        status=1
        tail -20 "$work/stderr"
    fi
}
run_app "real touches: Minecraft Essentials" "$b/MinecraftEssentials.dylib"
run_app "real touches: AutoTap and TouchPlus" "$b/AutoTap.dylib" "$b/TouchPlus.dylib"

echo "== world zip"
world="$work/world"
mkdir -p "$world/db" "$world/empty"
printf 'level' > "$world/level.dat"
printf 'My World' > "$world/levelname.txt"
head -c 3000000 /dev/urandom > "$world/db/000001.ldb"
: > "$world/db/LOG"
xcrun --sdk macosx clang -I"$root/src" -o "$work/zip" "$here/zip.c" "$root/src/BTZip.c" -lz
"$work/zip" "$world" "$work/world.mcworld"
unzip -tq "$work/world.mcworld"
mkdir "$work/out"
unzip -q "$work/world.mcworld" -d "$work/out"
for f in level.dat levelname.txt db/000001.ldb db/LOG; do
    cmp "$world/$f" "$work/out/$f" || status=1
done
test $status -eq 0 && echo "  ok  zip round trip"
exit $status
