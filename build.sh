#!/bin/bash
# 编译 SnapArea.app（本地、免签名依赖，ad-hoc 签名）
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)"

BUILD="$ROOT/build"
APP="$BUILD/SnapArea.app"
mkdir -p "$BUILD" "$ROOT/.build/tmp" "$ROOT/.build/modulecache"

export TMPDIR="$ROOT/.build/tmp"
export CLANG_MODULE_CACHE_PATH="$ROOT/.build/modulecache"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> 编译 Swift 源码"
swiftc -O -swift-version 5 \
  -target "$(uname -m)-apple-macos13.0" \
  -module-cache-path "$ROOT/.build/modulecache" \
  -framework Cocoa -framework Carbon \
  -o "$APP/Contents/MacOS/SnapArea" \
  src/main.swift

cp Info.plist "$APP/Contents/Info.plist"
if [ -f "$ROOT/assets/AppIcon.icns" ]; then
  cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# 用固定的自签名证书签名：TCC 按「证书」而非「代码哈希」认定程序，
# 这样重新编译安装后，屏幕录制授权不会失效。
if codesign --force --sign "SnapArea Dev" --identifier local.cuul.snaparea "$APP" >/dev/null 2>&1; then
  echo "==> 签名：SnapArea Dev（自签名，更新后权限保留）"
else
  echo "==> ad-hoc 签名（未找到 SnapArea Dev 证书，重编译后需重新授权）"
  codesign --force --sign - --identifier local.cuul.snaparea "$APP" >/dev/null 2>&1 || true
fi

echo "已生成: $APP"
