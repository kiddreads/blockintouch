#!/bin/bash
# Builds and runs the guest-path checks on an arm64 Mac (CI: .github/workflows/bedrock-guest.yml).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/../.."
V="$ROOT/Sources/Blockintouch/Engines/Bedrock/InApp/Vendor"
OUT="${1:-$(mktemp -d)}"
mkdir -p "$OUT"
clang -arch arm64 -O1 -o "$OUT/guest" "$HERE/guest.c"
LC="$V/LiveContainer/LiveContainer"
clang -arch arm64 -fobjc-arc -fmodules -w -I"$HERE/stub" -I"$LC" -I"$V/LiveContainer/litehook/src" -I"$V/LiveContainer/litehook/external/include" \
  -o "$OUT/harness" "$HERE/harness.m" "$LC/LCMachOUtils.m" "$LC/utils.m" "$V/LiveContainer/litehook/src/litehook.c" \
  -framework Foundation
echo "== patch"
"$OUT/harness" "$OUT/guest"
echo "== sign and load"
codesign --force --sign - "$OUT/guest"
"$OUT/harness" "$OUT/guest" --load
