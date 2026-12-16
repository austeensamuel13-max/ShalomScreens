#!/bin/zsh
# Builds "Shalom Screens.app" into ./Release. Usage: Tools/make_app.sh [debug|release]
# FAST=1 builds for this Mac only (about half the time), for trying changes; leave it off for a release.
set -e
cd "${0:A:h}/.."
CONFIG=${1:-release}
if [[ $CONFIG == release && -z "$FAST" && $(xcode-select -p) == *.app/* ]]; then
  # Universal needs Xcode's build system.
  swift build -c release --arch arm64 --arch x86_64
  # Xcode 26 and earlier put this in .build/apple, newer Xcode in .build/out; ask instead of guessing.
  BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/CueScreens
elif [[ $CONFIG == release ]]; then
  # Command Line Tools only: this Mac's architecture.
  swift build -c release
  BIN=$(swift build -c release --show-bin-path)/CueScreens
else
  swift build
  BIN=.build/debug/CueScreens
fi
APP=${APP:-"Release/Shalom Screens.app"}   # APP=... builds a second copy to try, leaving the one in use alone
# Replacing the app while it runs pulls its files out from under it: it crashes,
# relaunches, and macOS asks for the keychain password again. Quit it first,
# or FORCE=1 to replace it anyway. Show edits through the MCP never need a rebuild.
if [[ -z "$FORCE" ]] && pgrep -f "${PWD}/$APP/Contents/MacOS/CueScreens" >/dev/null; then
  echo "Shalom Screens is running from $APP. Quit it first, or run with FORCE=1. (Build is done; only the app copy was skipped.)" >&2
  exit 1
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/CueScreens"   # built as the CueScreens module (kept for compatibility); the executable keeps the CueScreens name
cp Resources/Info.plist "$APP/Contents/Info.plist"
# A fresh build number each build, so macOS refreshes its cached icon and info.
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(date +%Y%m%d.%H%M%S)" "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# The Claude connector rides inside the app for the Add to Claude button.
[[ -f Connector/CueScreens.mcpb ]] || Tools/make_mcpb.sh
cp Connector/CueScreens.mcpb "$APP/Contents/Resources/"
# Public domain Bibles (the KJV), read by the Bible tool.
cp -R Resources/Bibles "$APP/Contents/Resources/"
# The license and notices go with every copy (Apache 2.0, section 4); Settings, About opens them.
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp NOTICE "$APP/Contents/Resources/NOTICE.txt"
# Sign with an Apple Development identity when it is here, so macOS keeps
# the camera and Local Network permissions across builds; ad hoc otherwise.
IDENTITY=$(security find-identity -p codesigning -v 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')
if [[ -n "$IDENTITY" ]]; then
  codesign --force --deep --sign "$IDENTITY" "$APP"
else
  codesign --force --deep --sign - "$APP"
fi
echo "Built $APP"
