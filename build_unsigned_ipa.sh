#!/bin/bash
# 构建未签名 IPA —— 供 GitHub Actions 云编译 & 本地复现
# 不嵌入任何证书/描述文件；下载后用 AltStore / Sideloadly / TrollStore 签名安装
set -euo pipefail

cd "$(dirname "$0")"
export THEOS="${THEOS:-$HOME/theos}"

echo "==> [0/6] 环境检查"
xcodebuild -version | head -2
if [ ! -d "$THEOS/makefiles" ]; then
  echo "ERROR: Theos 未找到于 $THEOS"; exit 1
fi

# 动态获取 runner 的 iOS SDK 并软链进 Theos（不同 runner 版本不同）
SDK_PATH=$(xcrun --sdk iphoneos --show-sdk-path)
SDK_NAME=$(basename "$SDK_PATH")
SDK_VER=$(echo "$SDK_NAME" | grep -oE '[0-9]+\.[0-9]+' | head -1)
echo "==> iOS SDK: $SDK_NAME (ver=$SDK_VER)"
mkdir -p "$THEOS/sdks"
ln -sfn "$SDK_PATH" "$THEOS/sdks/$SDK_NAME"

echo "==> [1/6] 清理"
make clean 2>/dev/null || true
rm -rf .theos/obj Payload AirCast-unsigned.ipa

echo "==> [2/6] 编译 arm64 真机（TARGET_CODESIGN 置空，跳过 ldid 签名）"
JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 2)
make TARGET=iphone:clang:${SDK_VER}:14.0 TARGET_CODESIGN= -j"$JOBS"

APP=".theos/obj/debug/AirCast.app"
[ -d "$APP" ] || APP=".theos/obj/AirCast.app"
if [ ! -d "$APP" ]; then echo "ERROR: 未找到编译产物 AirCast.app"; exit 1; fi

echo "==> [3/6] 校验可执行文件架构"
lipo -info "$APP/AirCast"

echo "==> [4/6] 编译 LaunchScreen.storyboard -> LaunchScreen.storyboardc"
ibtool --compile "$APP/LaunchScreen.storyboardc" Resources/LaunchScreen.storyboard

echo "==> [5/6] 打包未签名 IPA"
rm -rf Payload && mkdir -p Payload
cp -r "$APP" Payload/
zip -qry AirCast-unsigned.ipa Payload
rm -rf Payload

echo "==> [6/6] 完成"
ls -lh AirCast-unsigned.ipa
shasum -a 256 AirCast-unsigned.ipa
echo "✅ 未签名 IPA 已生成: $(pwd)/AirCast-unsigned.ipa"
