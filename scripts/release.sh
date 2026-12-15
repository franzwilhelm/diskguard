#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PROJECT_DIR/Resources/Info.plist")"
REPOSITORY="${DISKGUARD_REPOSITORY:-franzwilhelm/diskguard}"
BASE_URL="${DISKGUARD_RELEASE_BASE_URL:-https://github.com/$REPOSITORY/releases/download/v$VERSION}"
OUT="$PROJECT_DIR/dist/release/v$VERSION"
ARCHIVE="DiskGuard-$VERSION-macos-arm64.zip"
"$PROJECT_DIR/scripts/package-app.sh"
rm -rf "$OUT"
mkdir -p "$OUT"
ditto -c -k --sequesterRsrc --keepParent "$PROJECT_DIR/dist/DiskGuard.app" "$OUT/$ARCHIVE"
SHA="$(shasum -a 256 "$OUT/$ARCHIVE" | awk '{print $1}')"
{
    printf '#!/bin/bash\nset -euo pipefail\n'
    printf 'APP_VERSION=%q\nARCHIVE_URL=%q\nARCHIVE_SHA256=%q\n' "$VERSION" "$BASE_URL/$ARCHIVE" "$SHA"
    cat "$PROJECT_DIR/scripts/lib/launch-agent.sh"
    cat "$PROJECT_DIR/scripts/install-release-body.sh"
} > "$OUT/install.sh"
chmod +x "$OUT/install.sh"
# Sparkle appcast: the EdDSA private key lives in the release machine's keychain (generate_keys).
NOTES_FILE="$OUT/${ARCHIVE%.zip}.md"
if [ -f "$PROJECT_DIR/RELEASE_NOTES.md" ]; then
    cp "$PROJECT_DIR/RELEASE_NOTES.md" "$NOTES_FILE"
fi
"$PROJECT_DIR/.build/artifacts/sparkle/Sparkle/bin/generate_appcast" \
    --embed-release-notes \
    --download-url-prefix "$BASE_URL/" \
    --link "https://github.com/$REPOSITORY/releases/tag/v$VERSION" \
    --maximum-versions 1 -o "$OUT/appcast.xml" "$OUT"
rm -f "$NOTES_FILE" "$OUT"/*.delta
(cd "$OUT" && shasum -a 256 "$ARCHIVE" install.sh appcast.xml > SHA256SUMS)
bash -n "$OUT/install.sh"
printf 'Release klar: %s\n' "$OUT"
printf 'Publiser:\ngh release create v%s dist/release/v%s/* --repo %s --target main --title "DiskGuard %s" --notes-file RELEASE_NOTES.md\n' "$VERSION" "$VERSION" "$REPOSITORY" "$VERSION"
