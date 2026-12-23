#!/bin/zsh
# Packages a built app for installing without the source: build/release/<EXECUTABLE_NAME>-<VERSION>.dmg (the app and a
# link to Applications), INSTALL.txt and SHA256SUMS.txt. Run ./scripts/build-app.sh first.
set -euo pipefail
cd "$(dirname "$0")/.."
source "${BRANDING_FILE:-./branding.env}"
APP="build/$APP_NAME.app"
[ -d "$APP" ] || { echo "No $APP: run ./scripts/build-app.sh first" >&2; exit 1; }
BUILT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
[ "$BUILT" = "$VERSION" ] || { echo "$APP is version $BUILT, branding.env says $VERSION: rebuild first" >&2; exit 1; }
codesign --verify --deep "$APP"

OUT=build/release
NAME="$EXECUTABLE_NAME-$VERSION"
rm -rf "$OUT"; mkdir -p "$OUT"

cat > "$OUT/INSTALL.txt" <<NOTES
$APP_NAME $VERSION: installing

1. Open $NAME.dmg and drag $APP_NAME to Applications.
2. The app isn't signed with an Apple Developer ID, so the first time macOS refuses to open it. Either:
   - open it once, then System Settings › Privacy & Security › "Open Anyway"; or
   - in Terminal: xattr -dr com.apple.quarantine "/Applications/$APP_NAME.app"
3. Open it: it lives in the menu bar. macOS asks for a permission the first time a feature needs one
   (System Audio Recording for per-app sound and several speakers, Accessibility for the volume and brightness keys).
Requires macOS 14.4 or later on a Mac with $( [ "$(uname -m)" = arm64 ] && echo "Apple silicon" || echo "an Intel processor" ).
NOTES

# Disk image: the app (copied with ditto so signatures and attributes stay intact), Applications, the notes.
STAGE=$(mktemp -d "/tmp/$EXECUTABLE_NAME-dmg.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
cp "$OUT/INSTALL.txt" "$STAGE/INSTALL.txt"
hdiutil create -quiet -volname "$APP_NAME $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 \
  "$OUT/$NAME.dmg"
hdiutil verify -quiet "$OUT/$NAME.dmg"
(cd "$OUT" && shasum -a 256 "$NAME.dmg" INSTALL.txt > SHA256SUMS.txt)
echo "packaged $OUT/$NAME.dmg"
