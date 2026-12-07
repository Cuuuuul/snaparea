#!/bin/bash
# 安装 SnapArea 到 ~/Applications 并注册登录自启
set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"
DEST="$HOME/Applications/SnapArea.app"
PLIST="$HOME/Library/LaunchAgents/local.snaparea.plist"
UID_NUM="$(id -u)"

echo "==> 1/4 编译"
"$HERE/build.sh"

echo "==> 2/4 安装到 $DEST"
mkdir -p "$HOME/Applications"
# 停掉正在运行的旧实例
pkill -f "$DEST/Contents/MacOS/SnapArea" 2>/dev/null || true
rm -rf "$DEST"
cp -R "$HERE/build/SnapArea.app" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

echo "==> 3/4 注册登录自启"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>local.snaparea</string>
    <key>ProgramArguments</key>
    <array>
        <string>$DEST/Contents/MacOS/SnapArea</string>
        <string>--launch-agent</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
PLISTEOF
launchctl bootout "gui/$UID_NUM/local.snaparea" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST"

echo "==> 4/4 启动并检查"
for _ in $(seq 1 20); do
  if pgrep -f "$DEST/Contents/MacOS/SnapArea" >/dev/null 2>&1; then
    echo "OK：SnapArea 已在菜单栏运行"
    break
  fi
  sleep 0.25
done
if ! pgrep -f "$DEST/Contents/MacOS/SnapArea" >/dev/null 2>&1; then
  echo "启动失败，改为直接打开试试："
  open "$DEST"
fi

cat <<EOF

安装完成。
  程序：$DEST
  自启：$PLIST
  截图：$HOME/Desktop/截图（Snap_*.png，7 天自动清理）
  快捷键：⌥⌘A（Option+Command+A，可在菜单里改）

首次使用请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选 SnapArea。
EOF
