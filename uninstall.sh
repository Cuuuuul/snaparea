#!/bin/bash
# 卸载 SnapArea：停自启、删程序（截图目录保留，可手动删除）
set -euo pipefail
DEST="$HOME/Applications/SnapArea.app"
PLIST="$HOME/Library/LaunchAgents/local.snaparea.plist"
UID_NUM="$(id -u)"

launchctl bootout "gui/$UID_NUM/local.snaparea" 2>/dev/null || true
pkill -f "$DEST/Contents/MacOS/SnapArea" 2>/dev/null || true
rm -f "$PLIST"
rm -rf "$DEST"
echo "已卸载。截图目录 ~/Desktop/截图 保留，可用 rm -rf ~/Desktop/截图 删除。"
