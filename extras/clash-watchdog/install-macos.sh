#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABEL="com.gemini-dev.clash-watchdog"
BIN_DIR="$HOME/.local/bin"
CFG_DIR="$HOME/.config/clash-watchdog"
STATE_DIR="$HOME/.local/state/clash-watchdog"
LAUNCH_DIR="$HOME/Library/LaunchAgents"
TARGET_BIN="$BIN_DIR/clash_watchdog.py"
TARGET_CFG="$CFG_DIR/config.json"
PLIST_PATH="$LAUNCH_DIR/$LABEL.plist"
INTERVAL="${INTERVAL:-30}"

if [[ "${1:-}" == "--uninstall" ]]; then
  UID_NUM="$(id -u)"
  launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || launchctl unload "$PLIST_PATH" 2>/dev/null || true
  rm -f "$PLIST_PATH" "$TARGET_BIN"
  echo "Uninstalled $LABEL (kept config at $TARGET_CFG and logs at $STATE_DIR)"
  exit 0
fi

mkdir -p "$BIN_DIR" "$CFG_DIR" "$STATE_DIR" "$LAUNCH_DIR"
cp "$SCRIPT_DIR/clash_watchdog.py" "$TARGET_BIN"
chmod 755 "$TARGET_BIN"

if [[ ! -f "$TARGET_CFG" ]]; then
  cp "$SCRIPT_DIR/config.example.json" "$TARGET_CFG"
  echo "Created default config: $TARGET_CFG"
else
  echo "Kept existing config: $TARGET_CFG"
fi

cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/python3</string>
        <string>$TARGET_BIN</string>
    </array>
    <key>StartInterval</key>
    <integer>$INTERVAL</integer>
    <key>RunAtLoad</key>
    <true/>
    <key>StandardErrorPath</key>
    <string>$STATE_DIR/stderr.log</string>
</dict>
</plist>
PLIST

UID_NUM="$(id -u)"
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || launchctl unload "$PLIST_PATH" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH" 2>/dev/null || launchctl load "$PLIST_PATH"

echo "Installed and started $LABEL (every ${INTERVAL}s)"
echo "Check matched nodes : $TARGET_BIN --list"
echo "Test without switch : $TARGET_BIN --dry-run"
echo "View switch log     : tail -f $STATE_DIR/watchdog.log"
