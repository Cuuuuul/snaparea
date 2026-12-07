#!/bin/bash
# 打包成可分享的 DMG（不含任何私钥，只有签名后的 app 和安装脚本）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
[ -n "$VERSION" ] || { echo "VERSION 文件为空" >&2; exit 1; }

STAGE="$ROOT/dist/SnapArea-$VERSION"
DMG="$ROOT/dist/SnapArea-$VERSION.dmg"
SHA="$DMG.sha256"

echo "==> 1/4 编译 Release Universal Binary"
# 强制 Release：即使外部环境带 DEBUG=1 也不产出调试版
env -u DEBUG "$ROOT/build.sh" >/dev/null

ARCHS="$(lipo -archs "$ROOT/build/SnapArea.app/Contents/MacOS/SnapArea")"
case "$ARCHS" in *arm64*) ;; *) echo "构建产物缺少 arm64: $ARCHS" >&2; exit 1 ;; esac
case "$ARCHS" in *x86_64*) ;; *) echo "构建产物缺少 x86_64: $ARCHS" >&2; exit 1 ;; esac

echo "==> 2/4 组装"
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

echo "==> 3/4 生成 DMG"
rm -f "$DMG" "$SHA"
hdiutil create -quiet -volname "SnapArea $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

echo "==> 4/4 生成 SHA-256 校验文件"
(cd "$ROOT/dist" && shasum -a 256 "SnapArea-$VERSION.dmg") > "$SHA"

echo "已生成: $DMG"
du -h "$DMG" | cut -f1
echo "校验文件: $SHA"
cat "$SHA"
