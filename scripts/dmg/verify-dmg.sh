#!/bin/bash
# Verify the finished image and the exact copy a user would drag to Applications.
set -euo pipefail
image=${1:?Specify the notarised DMG}
version=${2:?Specify the expected build number}

hdiutil verify -quiet "$image"
codesign --verify --strict "$image"
xcrun stapler validate "$image"
spctl --assess --type open --context context:primary-signature --ignore-cache "$image"

mount=$(mktemp -d "${TMPDIR:-/tmp}/siloquy-dmg.XXXXXXXX")
trap 'rmdir "$mount"' EXIT
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$image"
trap 'hdiutil detach -quiet "$mount" || exit 1; if [ -d "$mount" ]; then rmdir "$mount"; fi' EXIT
app="$mount/Siloquy.app"
test "$(plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")" = "$version"
codesign --verify --deep --strict "$app"
spctl --assess --type execute --ignore-cache "$app"
