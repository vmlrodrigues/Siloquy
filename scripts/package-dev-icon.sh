#!/bin/sh
# actool puts the larger representations in Assets.car, but some macOS
# surfaces read the standalone ICNS. Give both the full set of source sizes.
set -eu
resources=${1:?Missing waveform icon output directory}
source_dir=Siloquy/Assets.xcassets/AppIcon-Dev.appiconset
scratch=$(mktemp -d "${TMPDIR:-/tmp}/siloquy-icon.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
icons="$scratch/AppIcon-Dev.iconset"
mkdir "$icons"
for size in 16 32 128 256 512; do
    cp "$source_dir/$size-mac.png" "$icons/icon_${size}x${size}.png"
    cp "$source_dir/$((size * 2))-mac.png" "$icons/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$icons" -o "$resources/AppIcon-Dev.icns"
# Incremental builds can carry a second, stale icon from the release target.
rm -f "$resources/AppIcon.icns"
