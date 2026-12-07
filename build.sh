#!/bin/bash
# 编译 SnapArea.app（Universal Binary：arm64 + x86_64，本地 ad-hoc 签名）
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)"

VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
[ -n "$VERSION" ] || { echo "VERSION 文件为空" >&2; exit 1; }

BUILD="$ROOT/build"
APP="$BUILD/SnapArea.app"
BIN="$APP/Contents/MacOS/SnapArea"
TMP="$ROOT/.build"
mkdir -p "$BUILD" "$TMP/tmp" "$TMP/modulecache"

export TMPDIR="$TMP/tmp"
export CLANG_MODULE_CACHE_PATH="$TMP/modulecache"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# DEBUG=1：-Onone + -DDEBUG（调试入口 --self-test / --probe）；否则 Release 优化
if [ "${DEBUG:-0}" = "1" ]; then
  SWIFT_FLAGS=(-Onone -DDEBUG)
  BUILD_KIND="Debug"
else
  SWIFT_FLAGS=(-O)
  BUILD_KIND="Release"
fi

echo "==> 编译 Swift 源码（${BUILD_KIND} Universal Binary，v${VERSION}）"

compile_arch() {
  local arch="$1"
  local out="$2"
  swiftc -swift-version 5 \
    "${SWIFT_FLAGS[@]}" \
    -target "$arch-apple-macos13.0" \
    -module-cache-path "$TMP/modulecache" \
    -framework Cocoa -framework Carbon -framework ImageIO -framework UniformTypeIdentifiers \
    -framework Vision -framework CoreImage \
    -o "$out" \
    src/main.swift
}

ARM_BIN="$TMP/SnapArea-arm64"
X86_BIN="$TMP/SnapArea-x86_64"
compile_arch arm64 "$ARM_BIN"
compile_arch x86_64 "$X86_BIN"
if [ ! -f "$ARM_BIN" ] || [ ! -f "$X86_BIN" ]; then
  echo "编译失败：未生成单架构二进制" >&2
  exit 1
fi

lipo -create "$ARM_BIN" "$X86_BIN" -output "$BIN"
rm -f "$ARM_BIN" "$X86_BIN"

cp Info.plist "$APP/Contents/Info.plist"
# 版本号以根目录 VERSION 为准，避免 Info.plist 与发布包脱节
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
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

echo "==> 架构：$(lipo -archs "$BIN")"
echo "已生成: $APP"
