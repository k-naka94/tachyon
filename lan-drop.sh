#!/bin/sh
# Runs lan-drop. On 64-bit Intel or AMD Linux it uses the included program.
# Anywhere else, such as a Mac, it builds the program from the source in this folder first.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
ready="$here/bin/lan-drop-linux-x86_64"

if [ "$(uname -s)-$(uname -m)" = "Linux-x86_64" ] && [ -f "$ready" ]; then
    chmod +x "$ready"
    exec "$ready" "$@"
fi

if ! command -v cargo >/dev/null 2>&1 && [ -x "$HOME/.cargo/bin/cargo" ]; then
    PATH="$HOME/.cargo/bin:$PATH"
fi
if ! command -v cargo >/dev/null 2>&1; then
    echo "This needs Rust, which is free. Install it, then run this again:" >&2
    echo "  With Homebrew:  brew install rust" >&2
    echo "  Without it:     follow the steps at https://rustup.rs" >&2
    exit 1
fi

built="$here/target/release/lan-drop"
[ -x "$built" ] || echo "Building lan-drop. This happens once and can take a few minutes."
cargo build --quiet --release --locked --manifest-path "$here/Cargo.toml"

# Keep a Mac awake while it runs.
if command -v caffeinate >/dev/null 2>&1; then
    exec caffeinate -i "$built" "$@"
fi
exec "$built" "$@"
