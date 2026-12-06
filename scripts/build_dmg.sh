#!/bin/bash
# 编译“震迹”并打包成 DMG。
# 需要：macOS 26.6 或更高版本，已安装 Xcode 27。
# 用法：bash scripts/build_dmg.sh
# 可选环境变量：QUAKEGLASS_ARCHS（默认 "arm64 x86_64"，即同时支持 Apple 芯片和 Intel 芯片）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUILD_DIR="$ROOT/build"
DERIVED="$BUILD_DIR/DerivedData"
LOG="$BUILD_DIR/xcodebuild.log"
ARCHS_WANTED="${QUAKEGLASS_ARCHS:-arm64 x86_64}"

mkdir -p "$BUILD_DIR"

echo "==> 编译（架构：${ARCHS_WANTED}）"
set +e
xcodebuild \
  -project QuakeGlass.xcodeproj \
  -scheme QuakeGlass \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  -destination "generic/platform=macOS" \
  ARCHS="$ARCHS_WANTED" \
  ONLY_ACTIVE_ARCH=NO \
  build > "$LOG" 2>&1
STATUS=$?
set -e

if [ "$STATUS" -ne 0 ]; then
  echo "编译失败。错误如下（完整日志：${LOG}）："
  grep -E "error:|error :|fatal error" "$LOG" | cut -c1-600 | sort -u | head -200 || true
  echo "---- 日志末尾 ----"
  tail -n 40 "$LOG" | cut -c1-600
  exit 1
fi

echo "==> 编译通过。编译器警告（如有）："
grep -E "\.swift:[0-9]+:[0-9]+: warning:" "$LOG" | sort -u | head -100 || true

APP="$DERIVED/Build/Products/Release/QuakeGlass.app"
BIN="$APP/Contents/MacOS/QuakeGlass"

echo "==> 可执行文件包含的架构：$(lipo -archs "$BIN")"
echo "==> 检查签名"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> 自检"
# 最多等 180 秒，避免联网检查卡住。
perl -e 'alarm 180; exec @ARGV' "$BIN" --selftest

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
STAGE="$BUILD_DIR/dmg-stage"
DMG="$BUILD_DIR/QuakeGlass-$VERSION.dmg"

echo "==> 准备 DMG 内容"
rm -rf "$STAGE"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/震迹.app"
ln -s /Applications "$STAGE/应用程序"
cp "$ROOT/scripts/dmg_readme.txt" "$STAGE/首次打开必读.txt"
codesign --verify --deep --strict "$STAGE/震迹.app"

echo "==> 生成 DMG"
rm -f "$DMG"
ATTEMPT=1
until hdiutil create -volname "震迹" -srcfolder "$STAGE" -format UDZO -ov "$DMG"; do
  if [ "$ATTEMPT" -ge 3 ]; then
    echo "生成 DMG 失败。"
    exit 1
  fi
  ATTEMPT=$((ATTEMPT + 1))
  sleep 5
done
hdiutil verify "$DMG"

echo "==> 完成：$DMG"
shasum -a 256 "$DMG"
