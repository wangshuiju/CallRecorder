#!/bin/bash
# 编译并打包 build/小望听听.app（只需 Command Line Tools，无需 Xcode）
# 默认只编本机架构（开发快）；UNIVERSAL=1 时编 arm64 + x86_64 合成一个通用二进制（发布用）。
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/小望听听.app
BUILD_NUMBER=$(git rev-list --count HEAD 2>/dev/null || echo 0)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/donate" "$APP/Contents/Frameworks"
cp scripts/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
cp assets/icon/AppIcon.icns "$APP/Contents/Resources/"
cp -R assets/guide "$APP/Contents/Resources/guide"   # 引导窗口的海豚
cp assets/donate/*.jpg assets/donate/*.png "$APP/Contents/Resources/donate/"

ENGINE=$(./scripts/fetch-engine.sh)
cp "$ENGINE/silero_vad.onnx" THIRD-PARTY-NOTICES.txt "$APP/Contents/Resources/"

# 自动更新组件。用不到的去掉：头文件、给沙盒 App 用的 XPCServices、简体中文以外的语言
SPARKLE=$(./scripts/fetch-sparkle.sh)
FW="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$SPARKLE/Sparkle.framework" "$FW"
rm -rf "$FW"/{Headers,PrivateHeaders,Modules,XPCServices} "$FW"/Versions/B/{Headers,PrivateHeaders,Modules,XPCServices}
find "$FW/Versions/B" -name '*.lproj' ! -name Base.lproj ! -name zh_CN.lproj -prune -exec rm -rf {} +

# 两个程序：录音程序「小望听听」（常驻），转写程序「小望听听转写」（静态链接识别引擎，用完就退出）。
# 分开是为了让常驻的那个保持小、省内存。转写程序复用 Sources/ 里除 main.swift 以外的代码。
ENGINE_LIBS=(sherpa-onnx-c-api sherpa-onnx-core onnxruntime kaldi-native-fbank-core kaldi-decoder-core kaldi-hmm-gmm-core
  kaldi-native-io-core sherpa-onnx-kaldifst-core sherpa-onnx-fst sherpa-onnx-fstfar sherpa-onnx-fstngram kissfft-float
  ssentencepiece_core utf8proc c++)
SHARED=(); for F in Sources/*.swift; do [[ "$F" == Sources/main.swift ]] || SHARED+=("$F"); done

if [[ "${UNIVERSAL:-0}" == 1 ]]; then ARCHS="arm64 x86_64"; else ARCHS=$(uname -m); fi
compile() {   # compile <架构> <输出> <其它参数和源码…>
  local arch=$1 out=$2; shift 2
  xcrun swiftc -O -whole-module-optimization -swift-version 5 -target "$arch-apple-macos15.0" \
    -framework AppKit -framework CoreAudio -framework AudioToolbox -framework AVFoundation -framework IOKit "$@" -o "$out"
}
JOBS=()   # 同时编，快一些
for A in $ARCHS; do
  # Update/ 只编进录音程序：转写程序不需要自动更新
  compile "$A" "build/main-$A" Sources/*.swift Update/*.swift -F "$SPARKLE" -framework Sparkle \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks & JOBS+=($!)
  # -map：核对 THIRD-PARTY-NOTICES.txt 时看实际链接进了哪些库
  compile "$A" "build/asr-$A" "${SHARED[@]}" Asr/*.swift -module-name Asr -import-objc-header "$ENGINE/c-api.h" \
    -L"$ENGINE/lib" "${ENGINE_LIBS[@]/#/-l}" -Xlinker -dead_strip -Xlinker -map -Xlinker "build/asr-$A.map" & JOBS+=($!)
done
for J in "${JOBS[@]}"; do wait "$J"; done
merge() {   # merge <前缀> <程序名>
  local bins=(); for A in $ARCHS; do bins+=("build/$1-$A"); done
  xcrun lipo -create "${bins[@]}" -output "$APP/Contents/MacOS/$2"
  rm -f "${bins[@]}"
}
merge main 小望听听
merge asr 小望听听转写
xcrun strip -x "$APP/Contents/MacOS/小望听听转写" 2>/dev/null   # 去掉引擎的局部符号，约小四分之一；签名在下面重做
codesign --force --sign - --identifier com.wangshuiju.callrecorder.transcribe "$APP/Contents/MacOS/小望听听转写"
for X in Autoupdate Updater.app; do codesign --force --sign - "$FW/Versions/B/$X"; done
codesign --force --sign - "$FW"

# 没有 Apple 开发者证书：ad-hoc 签名，并把「指定要求」设为只认 Bundle ID。
# 这样系统隐私授权（麦克风、系统音频录制）记的是 Bundle ID 而不是每次构建的哈希，
# 升级新版不用重新授权。代价见 docs/开发说明.md「安全说明」。
codesign --force --sign - --identifier com.wangshuiju.callrecorder \
  -r='designated => identifier "com.wangshuiju.callrecorder"' "$APP"
echo "已生成 ${APP}（$(xcrun lipo -archs "$APP/Contents/MacOS/小望听听")，构建号 ${BUILD_NUMBER}）"
