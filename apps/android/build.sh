#!/bin/sh
# Builds Tachyon for Android with the SDK's own tools. The app uses no libraries but Kotlin's.
# Needs: ANDROID_HOME with build-tools, a platform and an NDK, plus Rust, Java and a Kotlin compiler.
#   sh apps/android/build.sh            a test build, signed with a throwaway key
#   KEY=… KEY_PASS=… sh apps/android/build.sh   a release build. The key is never part of the source.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
out="${OUT:-$root/build/android}"
version=$(sed -n 's/^version = "\(.*\)"/\1/p' "$root/Cargo.toml" | head -1)
number=$(echo "$version" | awk -F. '{ print $1 * 10000 + $2 * 100 + $3 }')
newest() { ls -d "$1"/* | sort -V | tail -1; }
tools="${BUILD_TOOLS:-$(newest "$ANDROID_HOME/build-tools")}"
ndk="${ANDROID_NDK_HOME:-$(newest "$ANDROID_HOME/ndk")}"
platform="$ANDROID_HOME/platforms/android-36/android.jar"
bin=$(ls -d "$ndk"/toolchains/llvm/prebuilt/*/bin | head -1)
rm -rf "$out/stage"
mkdir -p "$out/stage/lib" "$out/stage/assets/sounds" "$out/classes" "$out/dex" "$out/res"

# The shared core, for ordinary phones, older 32-bit ones, and emulators.
for pair in ${ABIS:-arm64-v8a:aarch64-linux-android:aarch64-linux-android armeabi-v7a:armv7-linux-androideabi:armv7a-linux-androideabi x86_64:x86_64-linux-android:x86_64-linux-android}; do
    abi=${pair%%:*}; rest=${pair#*:}; rust=${rest%%:*}; clang="$bin/${rest#*:}29-clang"
    name=$(echo "$rust" | tr a-z- A-Z_)
    env "CARGO_TARGET_${name}_LINKER=$clang" "CC_$(echo "$rust" | tr - _)=$clang" "AR_$(echo "$rust" | tr - _)=$bin/llvm-ar" \
        cargo build --quiet --release --locked --manifest-path "$root/Cargo.toml" -p tachyon-bridge --target "$rust" --target-dir "$out/rust"
    mkdir -p "$out/stage/lib/$abi"
    "$clang" -O2 -Wall -Wextra -Werror -shared -fPIC -fvisibility=hidden -Wl,-z,max-page-size=16384 -Wl,--gc-sections -Wl,--exclude-libs,ALL -Wl,-z,relro,-z,now -s \
        "$here/jni/bridge.c" "$out/rust/$rust/release/libtachyon_bridge.a" -ldl -lm -llog -o "$out/stage/lib/$abi/libtachyon.so"
done

# The same sounds and the same globe as the other versions.
cp "$root"/apps/sounds/*.wav "$out/stage/assets/sounds/"
{
    printf '#version 300 es\nprecision highp float;\nprecision highp int;\nin vec2 at;\nout vec4 fragColor;\n'
    printf 'uniform float t,flow,lit,lens,hawk,radius,ratio,progress,grainy;\nuniform vec2 size,center;\nuniform vec4 tint,purple;\n'
    sed -e '1,/^};/d' -e 's/qt_TexCoord0/at/g' -e 's/\*qt_Opacity//' "$root/apps/linux/globe.frag"
} > "$out/stage/assets/globe.frag"

"$tools/aapt2" compile --dir "$here/res" -o "$out/res.zip"
"$tools/aapt2" link -I "$platform" --manifest "$here/AndroidManifest.xml" --min-sdk-version 29 --target-sdk-version 36 \
    --version-code "$number" --version-name "$version" --java "$out/gen" -o "$out/base.apk" "$out/res.zip"
javac -nowarn -source 17 -target 17 -cp "$platform" -d "$out/classes" $(find "$out/gen" -name '*.java') 2>/dev/null
# shellcheck disable=SC2086
${KOTLINC:-kotlinc} -nowarn -jvm-target 17 -no-stdlib -cp "$platform:$KOTLIN_LIB:$out/classes" -d "$out/classes" "$here"/src/*.kt
# R8 leaves out everything that isn't used.
java -cp "$tools/lib/d8.jar" com.android.tools.r8.R8 --release --min-api 29 --lib "$platform" --pg-conf "$here/keep.txt" --output "$out/dex" \
    $(find "$out/classes" -name '*.class') "$KOTLIN_LIB"

apk="$out/Tachyon.apk"
cp "$out/base.apk" "$out/loose.apk"
(cd "$out/stage" && zip -qr "$out/loose.apk" assets && zip -q0r "$out/loose.apk" lib)
(cd "$out/dex" && zip -q "$out/loose.apk" classes.dex)
"$tools/zipalign" -f -P 16 4 "$out/loose.apk" "$out/even.apk"
if [ -z "${KEY:-}" ]; then
    KEY="$out/test.p12"; KEY_PASS=testing
    [ -f "$KEY" ] || keytool -genkeypair -keystore "$KEY" -storetype PKCS12 -storepass "$KEY_PASS" -alias tachyon -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Tachyon test build" 2>/dev/null
    echo "No release key given, so this is a test build."
fi
export KEY_PASS
"$tools/apksigner" sign --ks "$KEY" --ks-pass env:KEY_PASS --v1-signing-enabled false --out "$apk" "$out/even.apk"
"$tools/apksigner" verify "$apk"
echo "Done: $apk"
