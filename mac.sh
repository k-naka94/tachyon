#!/bin/sh
# Builds Tachyon for this Mac and puts it in Applications.
set -eu
. "$(dirname "$0")/apps/apple/common.sh"

command -v cargo >/dev/null 2>&1 || PATH="$HOME/.cargo/bin:$PATH"
command -v cargo >/dev/null 2>&1 || stop "This needs Rust, which is free. Install it, then run this again:" "    brew install rust"

MACOSX_DEPLOYMENT_TARGET=14.0 core "" macosx
# With your own certificate the Mac remembers its network permission between updates.
sign=$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')
xcode -destination "platform=macOS,arch=$(uname -m)" ONLY_ACTIVE_ARCH=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="${sign:--}"

folder=/Applications
[ -w "$folder" ] || { folder="$HOME/Applications"; mkdir -p "$folder"; }
if pgrep -xq Tachyon; then
    osascript -e 'quit app "Tachyon"' >/dev/null 2>&1 || true
    sleep 2
fi
rm -rf "$folder/Tachyon.app"
ditto "$build/xcode/Build/Products/Release/Tachyon.app" "$folder/Tachyon.app"
open "$folder/Tachyon.app"
echo "Done. Tachyon is in $folder and open now. If macOS asks about your local network, choose Allow."
