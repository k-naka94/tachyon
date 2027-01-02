#!/bin/sh
# Puts the web app together in build/web, ready to serve from /tachyon/app/.
set -eu
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd); out="${OUT:-$root/build/web}"
mkdir -p "$out/sounds"
cp "$here"/src/* "$here"/icons/*.png "$out/"
cp "$root"/apps/sounds/*.wav "$out/sounds/"
cp "$root/LICENSE" "$out/LICENSE.txt"
# The code reader (jsqr.js) comes with its own license.
sed -n '/^jsQR /,$p' "$root/CREDITS.txt" > "$out/jsqr-license.txt"
{
    printf '#version 300 es\nprecision highp float;\nprecision highp int;\nin vec2 at;\nout vec4 fragColor;\n'
    printf 'uniform float t,flow,lit,lens,hawk,radius,ratio,progress,grainy;\nuniform vec2 size,center;\nuniform vec4 tint,purple;\n'
    sed -e '1,/^};/d' -e 's/qt_TexCoord0/at/g' -e 's/\*qt_Opacity//' "$root/apps/linux/globe.frag"
} > "$out/globe.frag"
# A new version replaces the copy kept on the phone as soon as anything changed.
print=$(cd "$out" && find . -type f ! -name sw.js | LC_ALL=C sort | xargs cat | sha256sum | cut -c1-12)
sed "s/VERSION/$print/" "$here/src/sw.js" > "$out/sw.js"
echo "Done: $out"
