#!/bin/sh
# Checks the touch controls of Classic Java and Geode on a Mac: the file the app writes (its own
# sources, so it checks what ships), then tools/touch-native/BITTouch.m playing it under Mac
# Catalyst with made-up fingers. Pictures of the controls are kept if a folder is given.
#   tools/engine-touch-check/run.sh [folder-for-pictures]
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
HERE="$ROOT/tools/engine-touch-check"
TOUCH="$ROOT/Sources/Blockintouch/Engines/Horizon/Touch"
JAVA="$ROOT/Sources/Blockintouch/Engines/JavaTouch"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/Stubs.swift" <<'S'
import Foundation
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]
    init(from decoder: Decoder) throws { elements = try [Element](from: decoder) }
}
S
# The pixel art's icons without their UIKit drawing.
python3 - "$TOUCH/TouchPixelArt.swift" "$WORK/Icons.swift" <<'PY'
import sys
s = open(sys.argv[1]).read()
s = s[s.index("    static let icons"):s.index("    /// Keyed as web-controls.js")]
open(sys.argv[2], "w").write("enum TouchPixelArt {\n" + s + "}\n")
PY
swiftc -o "$WORK/convert" "$WORK/Icons.swift" "$WORK/Stubs.swift" "$TOUCH/TouchModel.swift" "$JAVA/JavaKeys.swift" \
    "$JAVA/JavaTouchFile.swift" "$HERE/main.swift"
"$WORK/convert" "$WORK"
SDK=$(xcrun --show-sdk-path)
xcrun clang -target "$(uname -m)-apple-ios14.0-macabi" -isysroot "$SDK" \
    -iframework "$SDK/System/iOSSupport/System/Library/Frameworks" -isystem "$SDK/System/iOSSupport/usr/include" \
    -L"$SDK/System/iOSSupport/usr/lib" -fobjc-arc -Wall -I"$HERE/stubs" -I"$ROOT/tools/touch-native" \
    "$ROOT/tools/touch-native/BITTouch.m" "$HERE/stubs/play.m" \
    -framework UIKit -framework Foundation -framework CoreGraphics -framework QuartzCore -framework GameController \
    -o "$WORK/play"
"$WORK/play" "$WORK" 2>"$WORK/log" || { grep -v Blockintouch "$WORK/log"; exit 1; }
if [ -n "$1" ]; then mkdir -p "$1" && cp "$WORK"/*.png "$1/"; fi
