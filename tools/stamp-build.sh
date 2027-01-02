#!/usr/bin/env bash
# Writes the build number and commit into a built app's Info.plist (read by Core/AppBuild.swift).
# Run it before signing: the signature covers Info.plist.
#
#   tools/stamp-build.sh <Blockintouch.app> <commit> [build number]
#
# The app may come from cached DerivedData with an earlier build's stamp, so both are always reset.
set -euo pipefail

APP=${1:?the .app}
COMMIT=${2:?the commit}
NUMBER=${3:-}
PLIST="$APP/Info.plist"
test -f "$PLIST" || { echo "$PLIST is missing" >&2; exit 1; }
[[ "$COMMIT" =~ ^[0-9a-f]{7,40}$ ]] || { echo "Not a commit: $COMMIT" >&2; exit 1; }
[[ -z "$NUMBER" || "$NUMBER" =~ ^[0-9]+$ ]] || { echo "Not a build number: $NUMBER" >&2; exit 1; }

buddy() { /usr/libexec/PlistBuddy -c "$1" "$PLIST"; }
buddy "Delete :BTCommit" >/dev/null 2>&1 || true
buddy "Delete :BTBuildNumber" >/dev/null 2>&1 || true
buddy "Add :BTCommit string ${COMMIT:0:7}"
if [ -n "$NUMBER" ]; then
    buddy "Add :BTBuildNumber string $NUMBER"
    buddy "Set :CFBundleVersion $NUMBER"
else
    buddy "Set :CFBundleVersion 1"
fi
echo "Stamped: build ${NUMBER:-(none)}, commit ${COMMIT:0:7}"
