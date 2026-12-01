#!/bin/sh
# Builds "build/wLED Music Show.app" (ad-hoc signed).
set -eu
cd "$(dirname "$0")"
swift build -c release
# Signed in a temp dir: iCloud-synced folders add Finder xattrs that codesign rejects.
TMP="$(mktemp -d)"
APP="$TMP/wLED Music Show.app"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/WLEDShow" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
xattr -cr "$APP"
codesign --force --sign - "$APP"
mkdir -p build
rm -rf "build/wLED Music Show.app"
ditto "$APP" "build/wLED Music Show.app"
rm -rf "$TMP"
codesign --verify "build/wLED Music Show.app" && echo "OK -> build/wLED Music Show.app"
