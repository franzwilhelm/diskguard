#!/bin/bash
# Build from source and install to ~/Applications, replacing a running DiskGuard.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_DIR="${DISKGUARD_INSTALL_DIR:-$HOME/Applications}"
source "$PROJECT_DIR/scripts/lib/launch-agent.sh"
"$PROJECT_DIR/scripts/package-app.sh"
mkdir -p "$INSTALL_DIR"
stop_diskguard
rm -rf "$INSTALL_DIR/DiskGuard.app"
ditto "$PROJECT_DIR/dist/DiskGuard.app" "$INSTALL_DIR/DiskGuard.app"
codesign --verify --deep --strict "$INSTALL_DIR/DiskGuard.app"
start_diskguard "$INSTALL_DIR/DiskGuard.app"
echo "Installert og startet: $INSTALL_DIR/DiskGuard.app"
