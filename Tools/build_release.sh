#!/bin/zsh
# A release build of Churchfront Screens for other Macs: universal, signed as
# Churchfront LLC (Developer ID, hardened runtime with
# Tools/release.entitlements, timestamp), notarized, stapled, zipped into
# Release/. Uses the same certificate and `churchfront-notary` profile as
# Churchfront Companion's Tools/build_release.sh.
set -eu
cd "${0:A:h}/.."
IDENTITY="Developer ID Application: Churchfront LLC (MKNXXJNQ5L)"
PROFILE=churchfront-notary
W=$(mktemp -d -t cuescreensrelease)
MCPB_IDENTITY="$IDENTITY" Tools/make_mcpb.sh
Tools/make_app.sh release
APP="Release/Churchfront Screens.app"
codesign --force --deep --options runtime --timestamp \
  --entitlements Tools/release.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" $W/notary.zip
xcrun notarytool submit $W/notary.zip --keychain-profile $PROFILE --no-s3-acceleration --wait
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose=2 "$APP"
OUT="Release/Churchfront Screens $(date +%Y-%m-%d).zip"
rm -f "$OUT"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT"
print "Signed, notarized and stapled: $OUT"
