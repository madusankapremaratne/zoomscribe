#!/usr/bin/env bash
# Builds build/ZoomScribe.app from the Swift package.
#
#   scripts/build-app.sh                      ad hoc signed, for this Mac
#   CONFIG=debug scripts/build-app.sh         debug build
#
# Release settings (see RELEASING.md):
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)"   sign for distribution (hardened runtime)
#   VERSION=1.2.0 BUILD=42                                     version shown to users / build number
#   SPARKLE_FEED_URL=https://.../appcast.xml                   turn on in-app updates
#   SPARKLE_PUBLIC_KEY=<EdDSA public key>                      key that signs updates
#
# Ad hoc builds skip the hardened runtime (it would block loading Sparkle.framework without a
# team ID). macOS ties privacy permissions to the signature, so ad hoc builds may ask again
# after each rebuild.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
APP="build/ZoomScribe.app"
IDENTITY="${SIGN_IDENTITY:--}"

swift build -c "$CONFIG" --product ZoomScribe
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/ZoomScribe" "$APP/Contents/MacOS/ZoomScribe"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# SwiftPM resource bundles of dependencies.
find "$BIN" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;
# Sparkle (binary framework from SwiftPM). ditto keeps its symlinks.
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"

PLIST="$APP/Contents/Info.plist"
set_plist() { /usr/libexec/PlistBuddy -c "Delete :$1" "$PLIST" 2>/dev/null || true; /usr/libexec/PlistBuddy -c "Add :$1 string $2" "$PLIST"; }
[ -n "${VERSION:-}" ] && set_plist CFBundleShortVersionString "$VERSION"
[ -n "${BUILD:-}" ] && set_plist CFBundleVersion "$BUILD"
if [ -n "${SPARKLE_FEED_URL:-}" ] && [ -n "${SPARKLE_PUBLIC_KEY:-}" ]; then
  set_plist SUFeedURL "$SPARKLE_FEED_URL"
  set_plist SUPublicEDKey "$SPARKLE_PUBLIC_KEY"
fi

if [ "$IDENTITY" = "-" ]; then
  SIGN=(codesign --force --timestamp=none --sign -)
  APP_SIGN=("${SIGN[@]}" --entitlements Support/ZoomScribe.entitlements)
else
  SIGN=(codesign --force --timestamp --options runtime --sign "$IDENTITY")
  APP_SIGN=("${SIGN[@]}" --entitlements Support/ZoomScribe.entitlements)
fi

# Sign inside out: Sparkle's helpers, the framework, then the app.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for item in "$SPARKLE/XPCServices/Installer.xpc" "$SPARKLE/XPCServices/Downloader.xpc" \
            "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app"; do
  [ -e "$item" ] || continue
  if [[ "$item" == *Downloader.xpc ]]; then
    "${SIGN[@]}" --preserve-metadata=entitlements "$item"
  else
    "${SIGN[@]}" "$item"
  fi
done
"${SIGN[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
# SwiftPM's *.bundle folders in Resources are plain resources (no Info.plist); the app's
# signature seals them.
"${APP_SIGN[@]}" "$APP"

codesign --verify --deep --strict "$APP"
echo "Built $APP ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST"), signed with ${IDENTITY/#-/ad hoc})"
