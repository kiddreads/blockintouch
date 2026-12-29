#!/bin/sh
# Copies horizon-prepare from horizon-rust/horizon at $1 (a commit) into vendor/horizon-prepare,
# replacing the fields it inherits from Horizon's workspace (the rest of Horizon isn't needed).
set -eu
commit="$1"
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
git -C "$work" init -q
git -C "$work" remote add origin https://github.com/horizon-rust/horizon.git
git -C "$work" sparse-checkout set --no-cone /crates/horizon-prepare/ /Cargo.toml
git -C "$work" fetch -q --depth 1 --filter=blob:none origin "$commit"
git -C "$work" checkout -q FETCH_HEAD
rust_version="$(sed -n '/^\[workspace.package\]/,/^\[/s/^rust-version *= *"\(.*\)"/\1/p' "$work/Cargo.toml")"
rm -rf "$here/vendor/horizon-prepare"
mkdir -p "$here/vendor"
cp -R "$work/crates/horizon-prepare" "$here/vendor/horizon-prepare"
manifest="$here/vendor/horizon-prepare/Cargo.toml"
sed -i.bak -e "s/^rust-version.workspace = true/rust-version = \"${rust_version:-1.95}\"/" \
    -e '/^\[lints\]/,/^workspace = true/d' "$manifest"
rm -f "$manifest.bak"
rm -rf "$work"
grep -n 'workspace' "$manifest" && { echo "still inherits from the workspace" >&2; exit 1; } || true
echo "horizon-prepare @ $commit -> $here/vendor/horizon-prepare"
