#!/usr/bin/env bash
# Builds build/ZoomScribe.app from the Swift package.
#   CONFIG=debug scripts/build-app.sh         debug build
#   SIGN_IDENTITY="Developer ID Application: ..." scripts/build-app.sh
# Without SIGN_IDENTITY the app is signed ad hoc. macOS ties privacy permissions to the
# signature, so with ad hoc signing you may be asked again after each rebuild.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
APP="build/ZoomScribe.app"

swift build -c "$CONFIG" --product ZoomScribe
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/ZoomScribe" "$APP/Contents/MacOS/ZoomScribe"
cp Support/Info.plist "$APP/Contents/Info.plist"
[ -f Support/AppIcon.icns ] && cp Support/AppIcon.icns "$APP/Contents/Resources/"
# SwiftPM resource bundles of dependencies, looked up from Contents/Resources.
find "$BIN" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;

codesign --force --options runtime --timestamp=none \
  --entitlements Support/ZoomScribe.entitlements \
  --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
