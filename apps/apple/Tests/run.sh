#!/bin/sh
# Builds the app's logic with the real core and tests it, without Xcode's help.
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cargo build --quiet --locked --manifest-path "$root/Cargo.toml" -p tachyon-bridge
target="${CARGO_TARGET_DIR:-$root/target}"
if [ "$(uname -s)" = Darwin ]; then more="-framework Security -framework SystemConfiguration"; else more="-lm -ldl -lpthread"; fi
# shellcheck disable=SC2086
swiftc -swift-version 5 -import-objc-header "$root/crates/bridge/tachyon.h" "$root"/apps/apple/Tachyon/Engine/*.swift "$root/apps/apple/Tests/main.swift" \
    "$target/debug/libtachyon_bridge.a" $more -o "$out/test"
"$out/test"
