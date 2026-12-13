#!/usr/bin/env bash
# Install a per-user LaunchAgent that starts APIMan at login. The menu-bar app
# hosts the local Broker, so this keeps the Broker available even when the
# popover/window is not open.
#
# Usage: ./install-launchagent.sh [/Applications/APIMan.app]
set -euo pipefail

APP_PATH="${1:-$HOME/Applications/APIMan.app}"
if [ ! -x "$APP_PATH/Contents/MacOS/APIMan" ]; then
    echo "APIMan.app 不存在或不可执行: $APP_PATH" >&2
    echo "请先运行 ./make-app.sh，并把 dist/APIMan.app 放到指定位置。" >&2
    exit 1
fi

PLIST="$HOME/Library/LaunchAgents/com.wangshenhao.APIMan.broker.plist"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.wangshenhao.APIMan.broker</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_PATH/Contents/MacOS/APIMan</string>
    </array>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl kickstart -k "gui/$(id -u)/com.wangshenhao.APIMan.broker"
echo "已安装 LaunchAgent: $PLIST"
