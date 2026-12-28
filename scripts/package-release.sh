#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP="$RUNNER_TEMP/DerivedData/Build/Products/Release/SimpPaint.app"
: "${APPLE_DEVID_APP_CERT_NAME:?Signing identity is required}"
: "${APPLE_ID_USER:?Apple ID is required}"
: "${APPLE_ID_PASS:?Apple app-specific password is required}"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Invalid app version' >&2; exit 1; }
[[ "$(lipo -archs "$APP/Contents/MacOS/SimpPaint")" == arm64 ]] || { echo 'Release must contain only arm64 code' >&2; exit 1; }
APP_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")
BUILD_NAME="SimpPaint-$VERSION"
DMG="$ROOT/dist/$BUILD_NAME-macOS-arm64.dmg"
WORK=$(mktemp -d "$RUNNER_TEMP/simppaint-release.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

echo "Signing app bundle"
# Keep Xcode's sandbox permissions and remove debugger access before distribution.
ENTITLEMENTS="$WORK/SimpPaint.entitlements"
codesign --display --entitlements - --xml "$APP" > "$ENTITLEMENTS"
if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.get-task-allow' "$ENTITLEMENTS" >/dev/null 2>&1; then
    /usr/libexec/PlistBuddy -c 'Delete :com.apple.security.get-task-allow' "$ENTITLEMENTS"
fi
codesign --force --sign "$APPLE_DEVID_APP_CERT_NAME" --entitlements "$ENTITLEMENTS" --options runtime --timestamp "$APP"
codesign --verify --deep --strict "$APP"

TEAM_ID=$(codesign -dv --verbose=2 "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')
[[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || { echo 'Missing team ID on signed app' >&2; exit 1; }

notarize() {
    # Keep normal output so Actions shows progress while Apple processes the submission.
    xcrun notarytool submit "$1" --apple-id "$APPLE_ID_USER" --password "$APPLE_ID_PASS" \
        --team-id "$TEAM_ID" --wait --timeout 40m
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}

echo "Notarizing app bundle"
ditto -c -k --keepParent "$APP" "$WORK/SimpPaint.zip"
notarize "$WORK/SimpPaint.zip" "$APP"

echo "Creating disk image"
mkdir -p "$ROOT/dist" "$WORK/staging"
ditto "$APP" "$WORK/staging/SimpPaint.app"
ln -s /Applications "$WORK/staging/Applications"
# Converting a sparse bundle produces a smaller DMG than compressing the folder directly.
hdiutil create -srcfolder "$WORK/staging" -volname "$BUILD_NAME" -format UDSB "$WORK/image.sparsebundle"
hdiutil convert "$WORK/image.sparsebundle" -format ULFO -ov -o "$DMG"

echo "Signing disk image"
codesign --sign "$APPLE_DEVID_APP_CERT_NAME" --timestamp --identifier "$APP_ID.dmg" "$DMG"

echo "Notarizing disk image"
notarize "$DMG" "$DMG"
codesign --verify --strict "$DMG"
hdiutil verify "$DMG"
printf '\nRelease ready: %s\n' "$DMG"
