#!/bin/sh
# Builds Tachyon for your iPhone and installs it. Plug the iPhone in, or have it on the same Wi-Fi
# if you have installed apps from this Mac before.
set -eu
. "$(dirname "$0")/apps/apple/common.sh"

# Homebrew's own Rust can't build for iPhone, so this needs rustup.
for place in "$HOME/.cargo/bin" /opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin; do
    if ! command -v rustup >/dev/null 2>&1 && [ -x "$place/rustup" ]; then PATH="$place:$PATH"; fi
done
command -v rustup >/dev/null 2>&1 || stop "Building for iPhone needs rustup, which is free. Install it, then run this again:" "    brew install rustup"
rustup run stable rustc --version >/dev/null 2>&1 || rustup toolchain install stable --profile minimal
rustup target add --toolchain stable aarch64-apple-ios

team="${TEAM:-$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p')}"
[ -n "$team" ] || stop "Xcode isn't signed in to your Apple account yet." \
    "Open Xcode, then Settings, then Accounts, and add it. Under Manage Certificates, add Apple Development." "Then run this again."

# Finds the iPhone before the long part.
list="$build/devices.json"
phone=""
if xcrun devicectl list devices --json-output "$list" >/dev/null 2>&1; then
    phone=$(/usr/bin/python3 - "$list" <<'PY'
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    about, link = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if about.get("platform") == "iOS" and link.get("pairingState") == "paired" and link.get("tunnelState") != "unavailable":
        print(d["identifier"]); break
PY
)
fi
[ -n "$phone" ] || stop "No iPhone found. Plug it in, unlock it and choose Trust, then run this again."

IPHONEOS_DEPLOYMENT_TARGET=17.0 core aarch64-apple-ios iphoneos
xcode -destination "generic/platform=iOS" -allowProvisioningUpdates DEVELOPMENT_TEAM="$team"

echo "Installing it on your iPhone."
xcrun devicectl device install app --device "$phone" "$build/xcode/Build/Products/Release-iphoneos/Tachyon.app" >"$build/install.log" 2>&1 || {
    tail -5 "$build/install.log" >&2
    stop "It built, but didn't install. Unlock the iPhone and check that Developer Mode is on" "(Settings, Privacy & Security, Developer Mode). Then run this again."
}
xcrun devicectl device process launch --device "$phone" io.github.k-naka94.tachyon >/dev/null 2>&1 || true
echo "Done. Tachyon is on your iPhone. When it asks about your local network, choose Allow."
