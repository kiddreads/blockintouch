#!/bin/bash
# Builds and runs the guest-path checks on an arm64 Mac (CI: .github/workflows/bedrock-guest.yml).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/../.."
V="$ROOT/Sources/Blockintouch/Engines/Bedrock/InApp/Vendor"
OUT="${1:-$(mktemp -d)}"
mkdir -p "$OUT"
clang -arch arm64 -O1 -o "$OUT/guest" "$HERE/guest.c"
clang -arch arm64 -fobjc-arc -fmodules -I"$V/LiveContainer" -I"$V/litehook" \
  -o "$OUT/harness" "$HERE/harness.m" "$V/LiveContainer/LCMachOUtils.m" "$V/LiveContainer/utils.m" "$V/litehook/litehook.c" \
  -framework Foundation
echo "== patch"
"$OUT/harness" "$OUT/guest"
echo "== sign and load"
codesign --force --sign - "$OUT/guest"
"$OUT/harness" "$OUT/guest" --load
