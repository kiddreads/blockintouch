#!/bin/bash
# Puts the Geode engine (out/crystall, from build.sh) into a built Blockintouch.app whose
# java_runtimes are already there.   tools/crystall/package.sh <Blockintouch.app>
set -euo pipefail

APP="$1"
OUT="out/crystall"
test -f "$OUT/Geode/Crystall.dylib"
rm -rf "$APP/Geode"
cp -R "$OUT/Geode" "$APP/Geode"

# Java 21's interpreter, a second VM next to the normal one (used only with Geode's No JIT setting)
JRE="$APP/java_runtimes/java-21-openjdk/lib"
if [ -f "$JRE/jvm.cfg" ]; then
  cp -R "$OUT/zero/." "$JRE/"
  if ! grep -q '^-zero ' "$JRE/jvm.cfg"; then
    awk 1 "$JRE/jvm.cfg" > "$JRE/jvm.cfg.new" # makes sure the last line ends
    echo '-zero KNOWN' >> "$JRE/jvm.cfg.new"
    mv "$JRE/jvm.cfg.new" "$JRE/jvm.cfg"
  fi
else
  echo "warning: no Java 21 in the app, playing without JIT is left out"
fi
du -sh "$APP/Geode"
