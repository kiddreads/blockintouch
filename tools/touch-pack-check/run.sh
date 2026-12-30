#!/bin/sh
# Imports a Bedrock touch pack on a Mac with the app's own reader and lists, for every style it gives,
# which texture each button takes. Also checks that each picture handed to Horizon has the texture's
# own pixels. The pack is only read (unzipped into a temporary folder); none of it goes in the repo.
#   tools/touch-pack-check/run.sh path/to/pack.mcaddon
set -e
[ -f "$1" ] || { echo "usage: $0 pack.mcaddon|pack.mcpack" >&2; exit 2; }
PACK=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/Sources/Blockintouch/Engines/Horizon/Touch"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/unpacked"
# The app unzips with ZIPFoundation (TouchPackStore); packs inside an .mcaddon are unzipped too.
unzip -q "$PACK" -d "$WORK/unpacked"
n=0
for inner in "$WORK"/unpacked/*.mcpack; do
    [ -f "$inner" ] || continue
    n=$((n + 1))
    unzip -q "$inner" -d "$WORK/unpacked/inner-$n"
done
swiftc -O -o "$WORK/check" "$SRC/TouchModel.swift" "$SRC/TouchPack.swift" "$(dirname "$0")/main.swift"
"$WORK/check" "$WORK/unpacked" "$WORK/installed"
