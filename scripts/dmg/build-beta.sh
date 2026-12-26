#!/bin/bash
# Build an isolated private source snapshot. Never change the installed app.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=${1:?Specify a new staging directory}
identity=${2:?Specify the Developer ID Application identity}
version=$(cat VERSION)
if [[ ! $version =~ ^([0-9]+\.[0-9]+\.[0-9]+)b[1-9][0-9]*$ ]]; then
    echo "Expected a beta snapshot with VERSION such as 0.19.0b1" >&2
    exit 1
fi
marketing=${BASH_REMATCH[1]}
mkdir -p "$(dirname "$work")"
mkdir "$work"
work=$(cd "$work" && pwd)
packages=${BETA_PACKAGES:-"$work/packages"}
app="$work/Siloquy.app"
entitlements="$PWD/Siloquy/Siloquy.entitlements"

# The beta uses the signed Release identity with the redesigned UI and icon.
# LOCAL_BUILD would also change permissions, shortcuts and the Dock badge.
GIT_LFS_SKIP_SMUDGE=1 xcodebuild -project Siloquy.xcodeproj -scheme Siloquy \
    -configuration Release -derivedDataPath "$work/derived" \
    -clonedSourcePackagesDirPath "$packages" -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates \
    CODE_SIGN_IDENTITY="$identity" CODE_SIGN_STYLE=Manual CODE_SIGNING_REQUIRED=YES \
    CODE_SIGN_ENTITLEMENTS="$entitlements" ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp \
    ARCHS=arm64 VALID_ARCHS=arm64 MACOSX_DEPLOYMENT_TARGET=14.0 REGISTER_APP_WITH_LAUNCH_SERVICES=NO \
    MARKETING_VERSION="$marketing" CURRENT_PROJECT_VERSION="$version" \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SILOQUY_REDESIGN SILOQUY_PRIVATE_BETA' \
    ASSETCATALOG_COMPILER_APPICON_NAME=AppIcon-Dev build
ditto "$work/derived/Build/Products/Release/Siloquy.app" "$app"
sh scripts/package-dev-icon.sh "$app/Contents/Resources"

sign() { codesign --force --sign "$identity" --options runtime --timestamp "$@"; }
sparkle="$app/Contents/Frameworks/Sparkle.framework"
for part in XPCServices/Downloader.xpc XPCServices/Installer.xpc Updater.app Autoupdate; do
    sign "$sparkle/Versions/B/$part"
done
sign "$sparkle"
sign --entitlements "$entitlements" "$app"
codesign --verify --strict --deep "$app"
test "$(/usr/bin/plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")" = "$version"
echo "Signed $app"
