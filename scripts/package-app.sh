#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_ID="no.franzvonderlippe.DiskGuard"
APP_DIR="$PROJECT_DIR/dist/DiskGuard.app"
BIN_DIR="$(swift build --package-path "$PROJECT_DIR" -c release --show-bin-path)"
swift build --package-path "$PROJECT_DIR" -c release
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$APP_DIR/Contents/Frameworks"
cp "$BIN_DIR/DiskGuard" "$APP_DIR/Contents/MacOS/DiskGuard"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$PROJECT_DIR/Resources/disk-janitor" "$APP_DIR/Contents/Resources/disk-janitor"
chmod +x "$APP_DIR/Contents/Resources/disk-janitor"
cp "$PROJECT_DIR/LICENSE" "$APP_DIR/Contents/Resources/LICENSE"
SPARKLE="$PROJECT_DIR/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
[ -d "$SPARKLE" ] || { echo "Fant ikke Sparkle.framework; kjør swift package resolve." >&2; exit 1; }
cp "$PROJECT_DIR/.build/artifacts/sparkle/Sparkle/LICENSE" "$APP_DIR/Contents/Resources/Sparkle-LICENSE"
ditto "$SPARKLE" "$APP_DIR/Contents/Frameworks/Sparkle.framework"
# Sparkle ships signed by its own Developer ID; re-sign so the whole bundle shares one identity.
codesign --force --sign "${DISKGUARD_SIGNING_IDENTITY:--}" --deep --options runtime \
    "$APP_DIR/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "${DISKGUARD_SIGNING_IDENTITY:--}" \
    --identifier "$APP_ID" \
    --requirements "=designated => identifier \"$APP_ID\"" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
plutil -lint "$APP_DIR/Contents/Info.plist"
echo "Pakket: $APP_DIR"
