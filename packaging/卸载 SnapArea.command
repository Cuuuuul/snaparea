#!/bin/bash
# SnapArea 卸载器 —— 双击运行
# 移除程序与登录自启；截图目录 ~/Desktop/截图 默认保留。

DEST="$HOME/Applications/SnapArea.app"
PLIST="$HOME/Library/LaunchAgents/local.snaparea.plist"
LABEL="local.snaparea"

echo ""
echo "== 卸载 SnapArea =="
echo ""

read -r -p "确定要卸载吗？(y/N) " answer
case "$answer" in
  y|Y|yes|YES) ;;
  *) echo "已取消。"; read -r -n 1 -p "按任意键关闭…"; exit 0 ;;
esac

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
pkill -f "$DEST/Contents/MacOS/SnapArea" 2>/dev/null || true
sleep 1
rm -rf "$DEST"
rm -f "$PLIST"
defaults delete local.cuul.snaparea 2>/dev/null || true

echo ""
echo "已卸载。截图仍保留在 ~/Desktop/截图（不需要的话手动删除即可）。"
echo "提示：系统设置 → 隐私与安全性 → 录屏与系统录音 里的 SnapArea 条目可以手动移掉。"
echo ""
read -r -n 1 -p "按任意键关闭…"
echo ""
