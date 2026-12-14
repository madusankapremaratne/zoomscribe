#!/usr/bin/env bash
# Builds a signed, notarized ZoomScribe-<version>.dmg. See RELEASING.md for the one-time setup.
#
#   VERSION=1.0.0 BUILD=1 \
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#   NOTARY_PROFILE=zoomscribe-notary \
#   [SPARKLE_FEED_URL=... SPARKLE_PUBLIC_KEY=...] \
#   scripts/release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

: "${VERSION:?set VERSION, e.g. 1.0.0}"
: "${BUILD:?set BUILD, a number that grows with every release}"
: "${SIGN_IDENTITY:?set SIGN_IDENTITY to your Developer ID Application identity}"
: "${NOTARY_PROFILE:?set NOTARY_PROFILE (xcrun notarytool store-credentials)}"

APP="build/ZoomScribe.app"
DMG="build/ZoomScribe-$VERSION.dmg"
STAGE="build/dmg"

notarize() {
  echo "Notarizing $1 ..."
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
}

CONFIG=release scripts/build-app.sh

# 1. Notarize and staple the app itself, so it also works outside the DMG.
ditto -c -k --keepParent "$APP" build/ZoomScribe-notarize.zip
notarize build/ZoomScribe-notarize.zip
xcrun stapler staple "$APP"
rm build/ZoomScribe-notarize.zip

# 2. Disk image with a shortcut to Applications.
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/ZoomScribe.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "ZoomScribe $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$STAGE"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

spctl --assess --type open --context context:primary-signature -v "$DMG"
shasum -a 256 "$DMG"
echo "Release ready: $DMG"

GENERATE_APPCAST="$(find .build/artifacts -path '*Sparkle*/bin/generate_appcast' -type f 2>/dev/null | head -1)"
if [ -n "${SPARKLE_FEED_URL:-}" ] && [ -n "$GENERATE_APPCAST" ]; then
  echo
  echo "For in-app updates, put the DMG in your updates folder and run:"
  echo "  $GENERATE_APPCAST <updates folder>"
  echo "then upload the folder's appcast.xml and DMG to where SPARKLE_FEED_URL points."
fi
