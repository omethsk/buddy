#!/bin/zsh
# Builds Buddy (Release), signs it with "Timetable Local Signing" so macOS keeps its permissions,
# installs it to ~/Applications and opens it.
set -euo pipefail
cd "$(dirname "$0")/.."
ID=$(security find-identity -p codesigning | awk '/Timetable Local Signing/ {print $2; exit}')
[ -n "$ID" ] || { echo "error: signing certificate missing; run scripts/make-signing-cert.sh"; exit 1; }
XCODE=/Applications/Xcode.app/Contents/Developer
A=build/Build/Products/Release/Buddy.app
W="$A/Contents/PlugIns/TimetableWidget.appex"
if [ -d "$XCODE" ]; then
  DEVELOPER_DIR=$XCODE xcodebuild -project Timetable.xcodeproj -scheme Timetable \
    -configuration Release -derivedDataPath build CODE_SIGNING_ALLOWED=NO build -quiet
  rm -rf "$A"/Contents/PlugIns/*.xctest(N)
  [ -d "$W" ] && codesign --force --options runtime --entitlements scripts/widget.entitlements --sign "$ID" "$W"
else
  # No Xcode: compile the app with Apple's command-line tools and put it inside a copy of the installed Buddy.
  # The icon, images, Info.plist and widget are carried over, so changes to those still need Xcode.
  [ -d ~/Applications/Buddy.app ] || { echo "error: without Xcode, an installed Buddy.app is needed to build from"; exit 1; }
  echo "Xcode not found: building with the command-line tools (widget and icons unchanged)"
  mkdir -p build/clt "${A:h}"
  swiftc -O -wmo -num-threads 8 -swift-version 5 -enable-bare-slash-regex -parse-as-library -suppress-warnings \
    -module-name Timetable -target arm64-apple-macosx14.0 -sdk "$(xcrun --show-sdk-path)" \
    App/**/*.swift Shared/**/*.swift -o build/clt/Buddy
  rm -rf "$A"
  cp -R ~/Applications/Buddy.app "$A"
  cp build/clt/Buddy "$A/Contents/MacOS/Buddy"
fi
codesign --force --options runtime --entitlements scripts/app.entitlements --sign "$ID" "$A"
codesign --verify --deep --strict "$A"
mkdir -p ~/Applications
pkill -x Timetable 2>/dev/null || true
pkill -x Buddy 2>/dev/null && sleep 1 || true
rm -rf ~/Applications/Timetable.app ~/Applications/Buddy.app
cp -R "$A" ~/Applications/
rm -rf "$A"  # keep only the installed copy, so Spotlight shows one Buddy
open ~/Applications/Buddy.app
