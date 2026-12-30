#!/bin/sh
# Checks the touch presets on a Mac: every preset has every official control (as a button or in its
# More tray), and no two controls Horizon draws overlap, on three screen shapes. Builds the model and
# Horizon's file writer from the app's own sources, so it checks what ships. Exits non-zero on failure.
#   tools/touch-check/run.sh
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/Sources/Blockintouch/Engines/Horizon/Touch"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
# The file writer without its app-only parts (paths, hashing, the store).
python3 - "$SRC/HorizonTouchFile.swift" "$WORK/HorizonTouchFile.swift" <<'PY'
import sys
s = open(sys.argv[1]).read()
s = s[:s.index("    /// Writes the file for this profile")] + "}\n"
s = s.replace("import CryptoKit\n", "").replace("import UIKit\n", "")
s = "\n".join(l for l in s.split("\n") if "AppPaths." not in l)
open(sys.argv[2], "w").write(s)
PY
cat > "$WORK/Stubs.swift" <<'S'
import Foundation
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]
    init(from decoder: Decoder) throws { elements = try [Element](from: decoder) }
}
// The icons are drawn with UIKit; the geometry doesn't need them.
enum TouchPixelArt { static let engineIcons: [String: [String]] = [:] }
S
swiftc -O -o "$WORK/check" "$WORK/Stubs.swift" "$SRC/TouchModel.swift" "$WORK/HorizonTouchFile.swift" \
    "$(dirname "$0")/main.swift"
"$WORK/check"
