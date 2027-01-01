#!/bin/sh
# Makes the Mac download: one Tachyon.dmg that runs on both Apple and Intel Macs.
set -eu
. "$(dirname "$0")/apps/apple/common.sh"

PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin:$PATH"
command -v rustup >/dev/null 2>&1 || stop "This needs rustup, which is free. Install it, then run this again:" "    brew install rustup"
rustup toolchain install stable --profile minimal >/dev/null 2>&1 || stop "Rust could not be downloaded. Check your connection and run this again."
rustup target add --toolchain stable aarch64-apple-darwin x86_64-apple-darwin >/dev/null 2>&1

export MACOSX_DEPLOYMENT_TARGET=14.0
core aarch64-apple-darwin arm
core x86_64-apple-darwin intel
mkdir -p "$build/lib/macosx"
lipo -create "$build/lib/arm/libtachyon_bridge.a" "$build/lib/intel/libtachyon_bridge.a" -output "$build/lib/macosx/libtachyon_bridge.a"

# A Developer ID comes with Apple's paid membership. Without one, people who download the app
# have to allow it once in System Settings.
sign=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')
xcode -destination "generic/platform=macOS" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="${sign:--}"

app="$build/xcode/Build/Products/Release/Tachyon.app"
codesign --verify --deep --strict "$app"
lipo "$app/Contents/MacOS/Tachyon" -verify_arch arm64 x86_64 || stop "The app is missing one of the two kinds of Mac."
stage=$(mktemp -d "$build/dmg.XXXXXX")
ditto "$app" "$stage/Tachyon.app"
ln -s /Applications "$stage/Applications"
mkdir "$stage/Licenses"
cp "$root/CREDITS.txt" "$stage/Licenses/"
[ ! -f "$root/LICENSE" ] || cp "$root/LICENSE" "$stage/Licenses/LICENSE.txt"
hdiutil create -quiet -ov -volname Tachyon -srcfolder "$stage" -format UDZO "$build/Tachyon.dmg"
[ -z "$sign" ] || codesign --sign "$sign" --timestamp "$build/Tachyon.dmg"
echo "Done: $build/Tachyon.dmg"
[ -n "$sign" ] || echo "It isn't signed with an Apple membership, so people have to choose Open Anyway once in System Settings, Privacy & Security."
open -R "$build/Tachyon.dmg"
