#!/bin/bash
# Prepare one local archive and IPA. Submission is a separate, manual step.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -ne 0 ]]; then
    echo "Usage: bash testflight.sh (local preparation only)" >&2
    exit 2
fi
umask 077
version=$(python3 -B Distribution/verify.py version)
mkdir -p build/TestFlight
out=$(mktemp -d "$PWD/build/TestFlight/$version.XXXXXX")
echo "Preparing $out"
cp ExportOptions.plist "$out/ExportOptions.plist"
verify() { python3 -B Distribution/verify.py "$1" "$out"; }
verify preflight
bash prepare.sh
source_zip="Siloquy-iPhone-$version-Source.zip"
python3 -B Distribution/snapshot.py "$out/$source_zip"
archive="$out/Siloquy.xcarchive"
xcodebuild archive -project Siloquy.xcodeproj -scheme Siloquy \
    -configuration Release -destination 'generic/platform=iOS' \
    -disableAutomaticPackageResolution -derivedDataPath build/Distribution \
    -archivePath "$archive" >"$out/archive.log" 2>&1 || {
    tail -40 "$out/archive.log" >&2
    exit 1
}
verify archive
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/Export" \
    -exportOptionsPlist "$out/ExportOptions.plist" >"$out/export.log" 2>&1 || {
    tail -40 "$out/export.log" >&2
    exit 1
}
verify ipa
python3 -B Distribution/snapshot.py "$out/$source_zip" --check
(cd "$out" && shasum -a 256 "$source_zip" > "$source_zip.sha256" &&
    shasum -a 256 "$source_zip" Export/Siloquy.ipa > SHA256SUMS)
echo "Verified locally. Nothing submitted. See $out/Export/Siloquy.ipa"
