#!/bin/zsh
# Builds Grabwell Sound & Display and wraps it in a .app in ./build. Every name and identifier comes from branding.env.
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${1:-release}
source "${BRANDING_FILE:-./branding.env}"

# At most BUILD_JOBS compilers at once (default 2), at low priority, so the build doesn't take over the Mac.
JOBS="${BUILD_JOBS:-2}"
nice -n 15 swift build -c "$CONFIG" -j "$JOBS"
BIN_DIR="$(swift build -c "$CONFIG" -j "$JOBS" --show-bin-path)"
APP="build/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin" "$APP/Contents/Helpers"
cp "$BIN_DIR/MacApp" "$APP/Contents/MacOS/$EXECUTABLE_NAME"
cp "$BIN_DIR/gsd" "$APP/Contents/Helpers/$COMMAND_NAME"
# No debug or local symbols in what ships (they would carry build paths); done before signing.
strip -S -x "$APP/Contents/MacOS/$EXECUTABLE_NAME" "$APP/Contents/Helpers/$COMMAND_NAME"
[ -d Resources ] && cp -R Resources/. "$APP/Contents/Resources/"

# Licence notices of the code we build on, shown in Settings › About.
cat > "$APP/Contents/Resources/ThirdPartyNotices.txt" <<'NOTICES'
Display control in this app builds on code adapted from Crisp (https://github.com/didriksg/crisp):

MIT License

Copyright (c) 2026 Didrik Galteland

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of
the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

Crisp began as a fork of FreeDisplay (https://github.com/huberdf/FreeDisplay), released under the MIT License:

Copyright (c) huberdf and FreeDisplay contributors
(Same MIT terms as above.)
NOTICES

[ -f Packaging/AppIcon.icns ] || { swift scripts/make-icon.swift build/AppIcon.iconset && iconutil -c icns build/AppIcon.iconset -o Packaging/AppIcon.icns; }
cp Packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

xml() { print -r -- "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$(xml "$APP_NAME")</string>
  <key>CFBundleDisplayName</key><string>$(xml "$APP_NAME")</string>
  <key>CFBundleIdentifier</key><string>$(xml "$BUNDLE_ID")</string>
  <key>CFBundleExecutable</key><string>$(xml "$EXECUTABLE_NAME")</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleShortVersionString</key><string>$(xml "$VERSION")</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.4</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>$(xml "${COPYRIGHT:-}")</string>
  <key>NSAudioCaptureUsageDescription</key><string>$(xml "$APP_NAME") uses apps' sound to set each app's volume and speaker, add effects, line up several speakers and mix a virtual microphone. Sound is processed in memory only and never recorded or sent anywhere.</string>
  <key>NSMicrophoneUsageDescription</key><string>Input Mix combines your microphones with apps' sound into a virtual microphone.</string>
  <key>NSAppleEventsUsageDescription</key><string>$(xml "$APP_NAME") shows what Music and Spotify are playing, controls them, and pauses them during calls.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Used to find AirPlay speakers on your network.</string>
  <key>AppCommandName</key><string>$(xml "$COMMAND_NAME")</string>
  <key>AppURLScheme</key><string>$(xml "$URL_SCHEME")</string>
  <key>AppUpdateFeed</key><string>$(xml "${UPDATE_FEED_URL:-}")</string>
  <key>AppHomePage</key><string>$(xml "${HOME_URL:-}")</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>$(xml "$BUNDLE_ID")</string>
      <key>CFBundleURLSchemes</key><array><string>$(xml "$URL_SCHEME")</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Signing: our self-signed "Grabwell Utilities" certificate when this Mac has it (the app keeps its macOS permissions
# and Keychain access across updates), otherwise ad hoc. Setup and backup: ~/.grabwell-signing/README.txt.
SIGN_DIR="${GRABWELL_SIGNING_DIR:-$HOME/.grabwell-signing}"
SIGN_KC="$HOME/Library/Keychains/grabwell-signing.keychain-db"
if [ -f "$SIGN_DIR/keychain-password.txt" ] && [ -f "$SIGN_KC" ]; then
  security unlock-keychain -p "$(cat "$SIGN_DIR/keychain-password.txt")" "$SIGN_KC"
  SIGN_ARGS=(--keychain "$SIGN_KC" --sign "Grabwell Utilities")
else
  SIGN_ARGS=(--sign -)
fi
codesign --force "${SIGN_ARGS[@]}" -i "$BUNDLE_ID.cli" "$APP/Contents/Helpers/$COMMAND_NAME" >/dev/null
codesign --force "${SIGN_ARGS[@]}" "$APP" >/dev/null
echo "built $APP"
