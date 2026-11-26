#!/bin/bash
# SnapArea 安装器 —— 双击运行即可
# 把同目录下的 SnapArea.app 装到 ~/Applications，并注册登录自启。

DIR="$(cd "$(dirname "$0")" && pwd)"
APP_SRC="$DIR/SnapArea.app"
DEST="$HOME/Applications/SnapArea.app"
PLIST="$HOME/Library/LaunchAgents/local.snaparea.plist"
LABEL="local.snaparea"

echo ""
echo "== SnapArea 安装 =="
echo ""

if [ ! -d "$APP_SRC" ]; then
  echo "找不到 SnapArea.app，请确认它和本安装器在同一个文件夹里（直接在这个窗口里运行，别单独拷走）。"
  echo ""
  read -r -n 1 -p "按任意键关闭…"
  exit 1
fi

# macOS 13 及以上
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 13 ]; then
  echo "需要 macOS 13 或更高版本。"
  read -r -n 1 -p "按任意键关闭…"
  exit 1
fi

echo "1/4 去除下载隔离标记…"
xattr -dr com.apple.quarantine "$APP_SRC" 2>/dev/null || true

echo "2/4 安装到 $DEST…"
pkill -f "$DEST/Contents/MacOS/SnapArea" 2>/dev/null || true
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP_SRC" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
xattr -cr "$DEST" 2>/dev/null || true

echo "3/4 注册登录自启…"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$DEST/Contents/MacOS/SnapArea</string>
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
launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null || open "$DEST"

echo "4/4 打开屏幕录制权限设置…"
sleep 1
open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture" 2>/dev/null || true

cat <<'DONEEOF'

────────────────────────────────────────
安装完成，还差最后一步（只做一次）：

  1. 在刚打开的「录屏与系统录音」里，把 SnapArea 的开关打开
     （列表里没有的话，先按一下 ⌥⌘A 触发一次，再回来勾）
  2. 从菜单栏相机图标里选「退出 SnapArea」，再打开
     ~/Applications/SnapArea.app
  3. 按 ⌥⌘A 框选试试

菜单栏会出现一个相机图标，所有操作都在里面：
  截取区域 / 设置快捷键… / 打开截图文件夹 / 立即清理 / 登录时自动启动 / 退出

截图存放在 ~/Desktop/截图，7 天后自动清理（只删 Snap_ 开头的 png）。
────────────────────────────────────────

DONEEOF
read -r -n 1 -p "按任意键关闭此窗口…"
echo ""
