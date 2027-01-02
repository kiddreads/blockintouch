#!/bin/bash
# Tests "Convert .jar" on a Mac with the command line tools: the converter's own sources, ZIPFoundation
# and main.swift. ZIPFOUNDATION may point at a checkout; else it is fetched.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$(cd "$HERE/../.." && pwd)/Sources/Blockintouch"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
ZIP="${ZIPFOUNDATION:-$OUT/ZIPFoundation}"
[ -d "$ZIP" ] || git clone -q --depth 1 --branch 0.9.19 https://github.com/weichsel/ZIPFoundation "$ZIP"
swiftc -emit-module -emit-library -static -module-name ZIPFoundation -o "$OUT/libZIPFoundation.a" \
  -emit-module-path "$OUT/ZIPFoundation.swiftmodule" "$ZIP"/Sources/ZIPFoundation/*.swift -suppress-warnings
swiftc -o "$OUT/test" -I "$OUT" -L "$OUT" -lZIPFoundation -lz \
  "$APP"/Core/{AppPaths,CoreTypes,Storage,ZipSupport}.swift "$APP"/Content/ContentTypes.swift \
  "$APP"/Engines/Horizon/Content/{HorizonFormats,HorizonContent}.swift \
  "$APP"/Engines/Horizon/Convert/*.swift "$HERE/main.swift"
"$OUT/test"
