#!/usr/bin/env bash
# Builds "build/Kiku.app". With `dmg`, also builds a DMG and (if NOTARY_PROFILE is set) notarizes it.
#
#   ./scripts/build.sh                 # ad-hoc signed app, for local use
#   SIGN_ID="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=notary ./scripts/build.sh dmg
#
# One-time notary setup: xcrun notarytool store-credentials notary --apple-id you@x.com --team-id TEAMID
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.0.0}"
BUILD="${BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
BUNDLE_ID="${BUNDLE_ID:-io.github.ashish16052.Kiku}"
SIGN_ID="${SIGN_ID:--}" # "-" = ad-hoc
APP="build/Kiku.app"

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN/Kiku" "$APP/Contents/MacOS/"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Kiku"
otool -l "$APP/Contents/MacOS/Kiku" | awk '/LC_RPATH/{getline;getline;print $2}' | grep CommandLineTools \
    | xargs -I{} install_name_tool -delete_rpath {} "$APP/Contents/MacOS/Kiku" || true

# Embed whisper.framework: arm64 only, no headers.
FW="$APP/Contents/Frameworks/whisper.framework"
cp -R "$BIN/whisper.framework" "$FW"
rm -rf "$FW/Headers" "$FW/Modules" "$FW/Versions/A/Headers" "$FW/Versions/A/Modules"
lipo "$FW/Versions/A/whisper" -thin arm64 -output "$FW/Versions/A/whisper"

sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuIcon.png Resources/MenuIcon@2x.png "$APP/Contents/Resources/"

# Silero voice activity detection model (MIT), pinned and verified like the whisper.cpp framework.
VAD=.build/ggml-silero-v5.1.2.bin
[[ -f "$VAD" ]] || curl -fsSL -o "$VAD" https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin
echo "29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf  $VAD" | shasum -a 256 -c - >/dev/null
cp "$VAD" "$APP/Contents/Resources/"

# Hardened runtime + timestamp only for real identities: ad-hoc + hardened fails library validation.
SIGN=(codesign --force --sign "$SIGN_ID")
[[ "$SIGN_ID" != "-" ]] && SIGN+=(--options runtime --timestamp)
"${SIGN[@]}" "$FW"
"${SIGN[@]}" --entitlements Resources/Kiku.entitlements "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"

[[ "${1:-}" == "dmg" ]] || exit 0

DMG="build/Kiku-$VERSION.dmg"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Kiku" -srcfolder "$STAGE" -format UDZO -quiet "$DMG"
rm -rf "$STAGE"
[[ "$SIGN_ID" != "-" ]] && codesign --sign "$SIGN_ID" --timestamp "$DMG"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
fi
echo "Built $DMG"
