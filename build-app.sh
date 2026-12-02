#!/bin/sh
# Builds "build/Dropsight.app".
# Signing: SIGN_IDENTITY (e.g. "Developer ID Application: …") if set, + notarization when NOTARY_PROFILE is set.
# Otherwise a stable self-signed identity kept in .signing/ — macOS then remembers the audio
# permission across rebuilds (an ad-hoc signature changes at every build, so TCC asks again).
set -eu
cd "$(dirname "$0")"
ROOT="$(pwd)"
NAME="Dropsight"
DEV_CN="wLED Music Show Dev"   # old name kept: a new signing identity would make macOS ask for the audio permission again
KC="$ROOT/.signing/dev.keychain-db"
KC_PW="wledshow-dev"   # protects only this local throwaway keychain

make_dev_identity() {
  mkdir -p .signing
  T="$(mktemp -d)"
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$DEV_CN" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
    -keyout "$T/key.pem" -out "$T/cert.pem" 2>/dev/null
  LEGACY=""
  case "$(openssl version)" in OpenSSL\ [3-9]*) LEGACY="-legacy" ;; esac
  openssl pkcs12 -export $LEGACY -inkey "$T/key.pem" -in "$T/cert.pem" -out "$T/id.p12" -passout pass:wledshow
  security create-keychain -p "$KC_PW" "$KC"
  security set-keychain-settings "$KC"          # no auto-lock
  security unlock-keychain -p "$KC_PW" "$KC"
  security import "$T/id.p12" -k "$KC" -P wledshow -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PW" "$KC" >/dev/null
  rm -rf "$T"
  echo "Identité de signature locale créée dans .signing/"
}

swift build -c release --product WLEDShow
# Assembled and signed in a temp dir: iCloud-synced folders add Finder xattrs that codesign rejects.
TMP="$(mktemp -d)"
APP="$TMP/$NAME.app"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/WLEDShow" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
# Beat This! neural beat tracker (Core ML), loaded from Contents/Resources
mkdir -p "$APP/Contents/Resources"
cp -R Models/BeatThis.mlmodelc Models/BeatThis-LICENSE.txt "$APP/Contents/Resources/"
# Discogs-EffNet music style model (Core ML; non-commercial licence: optional, the app guesses the style without it)
if [ -d Models/EffNetDiscogs.mlmodelc ]; then
  cp -R Models/EffNetDiscogs.mlmodelc Models/EffNetDiscogs-LICENSE.txt "$APP/Contents/Resources/"
fi
# Control page (served by the app, shown in its window)
cp -R Web "$APP/Contents/Resources/"
# Icon Composer icon: Liquid Glass on macOS 26 (Assets.car), plus AppIcon.icns for older systems
xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 14.2 --output-partial-info-plist "$TMP/icon.plist" >/dev/null
cp -R Resources/*.lproj "$APP/Contents/Resources/"   # Info.plist texts in the 5 languages
xattr -cr "$APP"

if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$SIGN_IDENTITY" --entitlements WLEDShow.entitlements --options runtime --timestamp "$APP"
else
  [ -f "$KC" ] || make_dev_identity
  security unlock-keychain -p "$KC_PW" "$KC"
  if ! codesign --force --keychain "$KC" --sign "$DEV_CN" --entitlements WLEDShow.entitlements --options runtime "$APP"; then
    echo "⚠️  Signature locale impossible : signature ad-hoc (macOS redemandera l'autorisation audio après chaque build)." >&2
    codesign --force --sign - --entitlements WLEDShow.entitlements "$APP"
  fi
fi

if [ -n "${SIGN_IDENTITY:-}" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
  ditto -c -k --keepParent "$APP" "$TMP/app.zip"
  xcrun notarytool submit "$TMP/app.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
fi

mkdir -p build
rm -rf "build/$NAME.app"
ditto "$APP" "build/$NAME.app"
rm -rf "$TMP"
codesign --verify "build/$NAME.app" && echo "OK -> build/$NAME.app"
