#!/bin/bash
# Runs the sword-block agent against a stand-in for an obfuscated game, loaded by its own class
# loader as under Forge, with a stand-in for the app's native code.   tools/swordblock/test/run.sh [JDK home]
set -euo pipefail

JDK="${1:-${JAVA_HOME:?pass a JDK home or set JAVA_HOME}}"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

"$HERE/../build-agent.sh" "$JDK/bin" "$WORK/agent.jar"
"$JDK/bin/javac" -d "$WORK/app" "$HERE/FakeApp.java" "$HERE/SystemLoader.java"
"$JDK/bin/javac" -d "$WORK/game" -cp "$WORK/app" "$HERE"/game/*.java
cc -dynamiclib -I "$JDK/include" -I "$JDK/include/darwin" -o "$WORK/libstub.dylib" "$HERE/stub.c"

# the library is loaded late once, as the app's is some way into start-up
for delay in 0 1500; do
  # as the app does it: the agent by environment variable, and on the class path with the rest of libs/
  got="$(JAVA_TOOL_OPTIONS="-javaagent:$WORK/agent.jar" "$JDK/bin/java" -Djava.system.class.loader=SystemLoader \
        -cp "$WORK/app:$WORK/agent.jar" FakeApp "$WORK/libstub.dylib" "$WORK/game" $delay | sed -n 's/^held //p' | tr '\n' ' ')"
  want="0 -1 2 -1 0 -1 0 -1 "
  if [ "$got" != "$want" ]; then echo "FAIL (delay $delay): got '$got', want '$want'"; exit 1; fi
  echo "ok (delay $delay): $got"
done
