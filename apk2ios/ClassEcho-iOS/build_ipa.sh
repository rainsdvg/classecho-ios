#!/usr/bin/env bash
# 在 macOS 上编译出「未签名」IPA，供 iPhone 端签名工具（TrollStore / ESign /
# Feather / 全能签）重签安装。
#
# 需要：Xcode 14+（含 iOS SDK），Command Line Tools。
# 不需要：Apple 开发者账号（本脚本显式关掉签名）。
set -euo pipefail

cd "$(dirname "$0")"

PROJECT="ClassEcho.xcodeproj"
SCHEME="ClassEcho"
ARCHIVE="build/ClassEcho.xcarchive"
OUT="ClassEcho-unsigned.ipa"

rm -rf build "$OUT" Payload
mkdir -p build

echo "==> archive（Release, generic/platform=iOS, 不签名）"
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  archive

APP="$ARCHIVE/Products/Applications/ClassEcho.app"
[ -d "$APP" ] || { echo "!! 找不到 $APP"; exit 1; }

echo "==> 打包 IPA"
mkdir -p Payload
cp -R "$APP" Payload/
( cd . && zip -qry "$OUT" Payload )
rm -rf Payload

echo "==> 完成：$OUT"
unzip -l "$OUT" | head -20
