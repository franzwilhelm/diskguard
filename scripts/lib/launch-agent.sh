# Shared by install.sh and the generated release installer.
# Starts DiskGuard at login. A normal quit (menu or Sparkle update) stays quit; a crash restarts it.
AGENT_LABEL="no.franzvonderlippe.DiskGuard"
AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"

stop_diskguard() {
    launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
    pkill -x DiskGuard 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -x DiskGuard >/dev/null || return 0
        sleep 0.5
    done
}

start_diskguard() {
    local app="$1"
    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs/DiskGuard"
    cat > "$AGENT_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$AGENT_LABEL</string>
    <key>ProgramArguments</key><array><string>$app/Contents/MacOS/DiskGuard</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>ProcessType</key><string>Interactive</string>
    <key>StandardOutPath</key><string>$HOME/Library/Logs/DiskGuard/app.out</string>
    <key>StandardErrorPath</key><string>$HOME/Library/Logs/DiskGuard/app.err</string>
</dict>
</plist>
PLIST
    plutil -lint "$AGENT_PLIST" >/dev/null
    launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST"
}
