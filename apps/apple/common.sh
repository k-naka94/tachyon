# Shared by mac.sh and iphone.sh.
root=$(cd "$(dirname "$0")" && pwd)
build="$root/build"
log="$build/xcode.log"

stop() { printf '\n%s\n' "$@" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || stop "This builds the Apple apps, so it has to run on a Mac."
xcodebuild -version >/dev/null 2>&1 || stop \
    "This needs Xcode, from the App Store. Open it once after installing, then run:" \
    "    sudo xcode-select -s /Applications/Xcode.app" "and try this again."
major=$(xcodebuild -version | sed -n 's/^Xcode \([0-9]*\).*/\1/p')
[ "$major" -ge 16 ] || stop "This needs Xcode 16 or newer. Yours is $major. Update it in the App Store."
mkdir -p "$build"

# The shared core, as a library Xcode links in: core <rust target or ""> <Xcode's name for the platform>
core() {
    echo "Building the shared core. The first time takes a few minutes."
    if [ -n "$1" ]; then
        rustup run stable cargo build --quiet --release --locked --manifest-path "$root/Cargo.toml" -p tachyon-bridge --target "$1" --target-dir "$build/rust"
        made="$build/rust/$1/release"
    else
        cargo build --quiet --release --locked --manifest-path "$root/Cargo.toml" -p tachyon-bridge --target-dir "$build/rust"
        made="$build/rust/release"
    fi
    mkdir -p "$build/lib/$2"
    cp "$made/libtachyon_bridge.a" "$build/lib/$2/"
}

xcode() {
    echo "Building the app."
    if ! xcodebuild -project "$root/apps/apple/Tachyon.xcodeproj" -scheme Tachyon -configuration Release \
        -derivedDataPath "$build/xcode" "$@" build >"$log" 2>&1; then
        grep -E "error:|BUILD FAILED" "$log" | sort -u | head -30 >&2 || true
        stop "The app didn't build. Send the lines above back to Claude. The full log is in $log"
    fi
}
