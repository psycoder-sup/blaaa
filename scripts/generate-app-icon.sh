#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
iconset="$temp/Blaaa.iconset"
mkdir "$iconset"

# Resize the approved square raster for the standard macOS iconset.
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Resources/Blaaa.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
done
for size in 16 128 256; do
    double=$((size * 2))
    cp "$iconset/icon_${double}x${double}.png" "$iconset/icon_${size}x${size}@2x.png"
done
sips -z 64 64 Resources/Blaaa.png --out "$iconset/icon_32x32@2x.png" >/dev/null
cp Resources/Blaaa.png "$iconset/icon_512x512@2x.png"
iconutil --convert icns --output Resources/Blaaa.icns "$iconset"
