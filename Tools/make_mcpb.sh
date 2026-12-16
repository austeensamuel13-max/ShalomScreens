#!/bin/zsh
# Builds Connector/CueScreens.mcpb, the one-click Claude desktop extension.
set -e
cd "${0:A:h}/.."
if [[ $(xcode-select -p) == *.app/* ]]; then
  swift build -c release --arch arm64 --arch x86_64 --product cuescreens-mcp
  # Xcode 26 and earlier put this in .build/apple, newer Xcode in .build/out; ask instead of guessing.
  BIN=$(swift build -c release --arch arm64 --arch x86_64 --product cuescreens-mcp --show-bin-path)/cuescreens-mcp
else
  # Command Line Tools only: this Mac's architecture.
  swift build -c release --product cuescreens-mcp
  BIN=$(swift build -c release --show-bin-path)/cuescreens-mcp
fi
STAGE=$(mktemp -d)
mkdir -p "$STAGE/server"
cp "$BIN" "$STAGE/server/cuescreens-mcp"
# Tools/build_release.sh sets MCPB_IDENTITY to the Developer ID, so the
# server inside the app passes notarization; ad hoc otherwise.
if [[ -n ${MCPB_IDENTITY:-} ]]; then
  codesign --force --options runtime --timestamp --sign "$MCPB_IDENTITY" "$STAGE/server/cuescreens-mcp"
else
  codesign --force --sign - "$STAGE/server/cuescreens-mcp"
fi
cp Design/Logo/mark-icon-1024.png "$STAGE/icon.png" && sips -Z 512 "$STAGE/icon.png" >/dev/null
cp Connector/manifest.json "$STAGE/manifest.json"
# The license and notices go with the connector too (Apache 2.0, section 4).
cp LICENSE "$STAGE/LICENSE"
cp NOTICE "$STAGE/NOTICE"
rm -f Connector/CueScreens.mcpb
(cd "$STAGE" && zip -qr -X "$OLDPWD/Connector/CueScreens.mcpb" manifest.json icon.png server LICENSE NOTICE)
rm -rf "$STAGE"
echo "Built Connector/CueScreens.mcpb"
