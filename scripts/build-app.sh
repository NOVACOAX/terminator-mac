#!/bin/bash
# Builds build/Terminator.app (release). Minimal for now; packaging of the CLI tools comes later.
# Signing identity: $TERMINATOR_SIGN_IDENTITY (default "-" = ad-hoc).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Terminator
bin="$(swift build -c release --show-bin-path)"

app="build/Terminator.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Terminator" "$app/Contents/MacOS/Terminator"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuBarGlyph.png "Resources/MenuBarGlyph@2x.png" "$app/Contents/Resources/"
codesign --force --sign "${TERMINATOR_SIGN_IDENTITY:--}" "$app"
echo "Built $app"
