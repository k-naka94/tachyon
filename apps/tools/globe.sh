#!/bin/sh
# Translates the globe's shader for Apple's graphics system. Needs qsb from Qt's shader tools.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
qsb=$(command -v qsb || echo /usr/lib/qt6/bin/qsb)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
"$qsb" --msl 20 -o "$work/globe.qsb" "$here/linux/globe.frag"
"$qsb" -x msl,20 -o "$work/globe.metal" "$work/globe.qsb" >/dev/null
out="$here/apple/Tachyon/Globe.txt"
{
    echo "// Made from apps/linux/globe.frag by apps/tools/globe.sh. Change that file, not this one."
    sed '/^fragment /,$d' "$work/globe.metal"
    cat <<'MSL'
struct Corner
{
    float4 position [[position]];
    float2 qt_TexCoord0 [[user(locn0)]];
};

// One triangle that covers the whole window.
vertex Corner corner(uint i [[vertex_id]])
{
    float2 at = float2((i << 1) & 2, i & 2);
    return { float4(at.x * 2.0 - 1.0, 1.0 - at.y * 2.0, 0.0, 1.0), at };
}

MSL
    sed -n '/^fragment /,$p' "$work/globe.metal"
} > "$out"
echo "Wrote $out"
