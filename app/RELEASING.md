# Releasing ZoomScribe

Distribution is a notarized DMG, signed with a Developer ID, with optional in-app updates through
Sparkle. The Mac App Store is not a target: the app records other apps' audio and is not sandboxed.

## One-time setup

1. **Developer ID certificate.** In an Apple Developer account, create a "Developer ID Application"
   certificate and install it in your login keychain. Its name is the signing identity:

       security find-identity -v -p codesigning
       # "Developer ID Application: Your Name (TEAMID)"

2. **Notarization credentials.** Create an app-specific password at appleid.apple.com, then store
   it in the keychain under a profile name:

       xcrun notarytool store-credentials zoomscribe-notary \
         --apple-id you@example.com --team-id TEAMID

3. **Update signing key (optional, for in-app updates).** Sparkle signs updates with an EdDSA key.
   Build once (`swift build -c release`) so SwiftPM downloads Sparkle's tools, then:

       $(find .build/artifacts -path '*Sparkle*/bin/generate_keys' -type f | head -1)

   It stores the private key in your keychain and prints the public key. Keep the private key safe:
   without it you cannot ship updates to existing installs.

4. **Update feed (optional).** Choose where `appcast.xml` and the DMGs are served from, for example
   GitHub Pages or a release bucket: `https://example.com/zoomscribe/appcast.xml`.

## Each release

    cd app
    swift test
    VERSION=1.0.0 BUILD=1 \
    SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
    NOTARY_PROFILE=zoomscribe-notary \
    SPARKLE_FEED_URL=https://example.com/zoomscribe/appcast.xml \
    SPARKLE_PUBLIC_KEY=<public key from generate_keys> \
    scripts/release.sh

`BUILD` must increase with every release; Sparkle compares it to decide what is newer.
The script builds, signs inside out (Sparkle's helpers, Sparkle, the app), notarizes and staples the
app, wraps it in `build/ZoomScribe-<version>.dmg`, then signs, notarizes and staples the DMG.

For updates, copy the DMG into your updates folder, run Sparkle's `generate_appcast` on that folder
(the script prints the exact path), and upload the folder.

Leave out `SPARKLE_*` to ship without in-app updates; the update menu items are then hidden.

## Checks before publishing

- `spctl --assess -vv --type exec build/ZoomScribe.app` says "accepted, source=Notarized Developer ID".
- On a Mac that never ran ZoomScribe: open the DMG, drag to Applications, launch, run onboarding's
  System Audio Recording check, record a short Zoom call, transcribe it.

## Known packaging caveat

SwiftPM's generated resource lookup for dependencies checks next to the `.app` folder rather than
`Contents/Resources`, falling back to the build machine's path. The only dependency resource that is
read at runtime (swift-transformers' fallback tokenizer configs) is used only when a tokenizer has no
config, which Whisper tokenizers always have. If a future dependency reads its bundle, this needs a
fix (for example a resource accessor override) before release.
