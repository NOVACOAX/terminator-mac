#!/bin/bash
# Builds build/Terminator.app.
#   scripts/build-app.sh [--release]
# --release: ad-hoc signature (-s -), the way public releases are signed.
# Otherwise the signing identity is $TERMINATOR_SIGN_IDENTITY (default "-" = ad-hoc), so a developer can
# sign local builds with their own certificate and keep macOS permissions across rebuilds.
# $TERMINATOR_ARCHS (default "arm64 x86_64") picks the architectures, e.g. TERMINATOR_ARCHS=arm64.
set -euo pipefail
cd "$(dirname "$0")/.."

release=0
[ "${1:-}" = "--release" ] && release=1

version="$(tr -d '[:space:]' < VERSION)"
build="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
archs="${TERMINATOR_ARCHS:-arm64 x86_64}"

arch_args=()
for a in $archs; do arch_args+=(--arch "$a"); done
swift build -c release "${arch_args[@]}"
bin="$(swift build -c release "${arch_args[@]}" --show-bin-path)"

app="build/Terminator.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$bin/Terminator" "$app/Contents/MacOS/Terminator"
cp "$bin/term" "$bin/terminator-awake" "$app/Contents/Helpers/"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuBarGlyph.png "Resources/MenuBarGlyph@2x.png" "$app/Contents/Resources/"
cp -R extension "$app/Contents/Resources/extension"
rm -f "$app/Contents/Resources/extension/key.pem"

plist="$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$plist"

strip -x "$app/Contents/MacOS/Terminator" "$app/Contents/Helpers/term" "$app/Contents/Helpers/terminator-awake"

if [ "$release" -eq 1 ]; then identity="-"; else identity="${TERMINATOR_SIGN_IDENTITY:--}"; fi
# Inside-out: helpers first, then the bundle.
codesign --force --sign "$identity" "$app/Contents/Helpers/term" "$app/Contents/Helpers/terminator-awake"
codesign --force --sign "$identity" "$app"
codesign --verify --strict "$app"

kb="$(du -sk "$app" | cut -f1)"
echo "Built $app  version $version ($build)  archs: $(lipo -archs "$app/Contents/MacOS/Terminator")  size: $((kb / 1024)).$(( (kb % 1024) * 10 / 1024 )) MB"
if [ "$kb" -gt $((25 * 1024)) ]; then
    echo "error: bundle is larger than 25 MB" >&2
    exit 1
fi
