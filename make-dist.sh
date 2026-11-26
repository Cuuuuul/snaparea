#!/bin/bash
# 打包成可分享的 DMG（不含任何私钥，只有签名后的 app 和安装脚本）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="1.0"
STAGE="$ROOT/dist/SnapArea-$VERSION"
DMG="$ROOT/dist/SnapArea-$VERSION.dmg"

echo "==> 1/3 编译"
"$ROOT/build.sh" >/dev/null

echo "==> 2/3 组装"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$ROOT/build/SnapArea.app" "$STAGE/SnapArea.app"
cp "$ROOT/packaging/安装 SnapArea.command" "$STAGE/安装 SnapArea.command"
cp "$ROOT/packaging/卸载 SnapArea.command" "$STAGE/卸载 SnapArea.command"
cp "$ROOT/packaging/使用说明.txt" "$STAGE/使用说明.txt"
# 统一权限，避免别人挂载后脚本不可读
chmod -R a+rX "$STAGE"
chmod 755 "$STAGE/安装 SnapArea.command" "$STAGE/卸载 SnapArea.command"
chmod 644 "$STAGE/使用说明.txt"
xattr -cr "$STAGE" 2>/dev/null || true

echo "==> 3/3 生成 DMG"
rm -f "$DMG"
hdiutil create -quiet -volname "SnapArea $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

echo "已生成: $DMG"
du -h "$DMG" | cut -f1
