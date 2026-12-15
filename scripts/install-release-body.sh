# Appended to release-specific constants and launch-agent helpers by release.sh.
# This file is a template; use the generated install.sh from a release.
fail() { echo "DiskGuard: $*" >&2; exit 1; }
[ "$(uname -s)" = Darwin ] || fail 'Krever macOS 14 eller nyere.'
[ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ] || fail 'Krever Apple Silicon (M1 eller nyere).'
OS_MAJOR="$(sw_vers -productVersion | cut -d . -f 1)"
[ "$OS_MAJOR" -ge 14 ] || fail 'Krever macOS 14 eller nyere.'
[ "$(id -u)" -ne 0 ] || fail 'Kjør uten sudo; appen installeres for din bruker.'
INSTALL_DIR="${DISKGUARD_INSTALL_DIR:-$HOME/Applications}"
mkdir -p "$INSTALL_DIR"
LOCK_DIR="$INSTALL_DIR/.diskguard-install.lock"
mkdir "$LOCK_DIR" 2>/dev/null || fail "En installasjon pågår allerede. Hvis en tidligere installasjon ble avbrutt, fjern $LOCK_DIR og prøv igjen."
STAGE=""
COMMITTED=no
cleanup() {
    local result=$?
    trap - EXIT
    if [ -n "$STAGE" ]; then
        if [ "$COMMITTED" = no ] && [ -d "$STAGE/Previous.app" ]; then
            rm -rf "$INSTALL_DIR/DiskGuard.app"
            mv "$STAGE/Previous.app" "$INSTALL_DIR/DiskGuard.app"
            if [ "${DISKGUARD_NO_START:-0}" != 1 ]; then
                start_diskguard "$INSTALL_DIR/DiskGuard.app" || true
            fi
        fi
        rm -rf "$STAGE"
    fi
    rmdir "$LOCK_DIR" 2>/dev/null || true
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
STAGE="$(mktemp -d "$INSTALL_DIR/.diskguard-install.XXXXXX")"
echo "Installerer DiskGuard $APP_VERSION …"
if [ -n "${DISKGUARD_ARCHIVE_PATH:-}" ]; then
    cp "$DISKGUARD_ARCHIVE_PATH" "$STAGE/app.zip"
else
    curl --fail --location --proto '=https' --tlsv1.2 --retry 3 \
        --connect-timeout 20 "$ARCHIVE_URL" -o "$STAGE/app.zip"
fi
ACTUAL="$(shasum -a 256 "$STAGE/app.zip" | awk '{print $1}')"
[ "$ACTUAL" = "$ARCHIVE_SHA256" ] || fail 'Apppakken har feil kontrollsum. Ingen app er erstattet.'
ditto -x -k "$STAGE/app.zip" "$STAGE/unpacked"
APP="$STAGE/unpacked/DiskGuard.app"
[ -d "$APP" ] || fail 'Apppakken mangler DiskGuard.app.'
codesign --verify --deep --strict "$APP"
IDENTIFIER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
[ "$IDENTIFIER" = no.franzvonderlippe.DiskGuard ] || fail 'Feil appidentitet i pakken.'
if [ "${DISKGUARD_NO_START:-0}" != 1 ]; then
    stop_diskguard
fi
if [ -e "$INSTALL_DIR/DiskGuard.app" ]; then
    mv "$INSTALL_DIR/DiskGuard.app" "$STAGE/Previous.app"
fi
mv "$APP" "$INSTALL_DIR/DiskGuard.app"
if [ "${DISKGUARD_NO_START:-0}" != 1 ]; then
    start_diskguard "$INSTALL_DIR/DiskGuard.app"
fi
COMMITTED=yes
echo "Installert: $INSTALL_DIR/DiskGuard.app"
echo 'DiskGuard ligger i menylinjen og starter ved innlogging. Oppdateringer kommer automatisk.'
