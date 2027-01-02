#!/bin/bash
# Builds the sword-block agent, Java 8 bytecode.   tools/swordblock/build-agent.sh <JDK bin> <out.jar>
set -euo pipefail

JDK="$1"
JAR="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
CLASSES="$(mktemp -d)"
trap 'rm -rf "$CLASSES"' EXIT

"$JDK/javac" -source 1.8 -target 1.8 -Xlint:-options -encoding UTF-8 -d "$CLASSES" "$HERE"/java/com/blockintouch/sword/*.java
mkdir -p "$(dirname "$JAR")"
"$JDK/jar" cfm "$JAR" "$HERE/MANIFEST.MF" -C "$CLASSES" .
