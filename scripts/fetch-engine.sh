#!/bin/bash
# 取编译用的语音识别引擎（sherpa-onnx 静态库、C 头文件）和随 App 打包的语音检测模型，放到 vendor/engine/。
# 每个文件都核对 sha256，不对就删掉并报错。已经取过的不再下载。
# 升级引擎：改版本号和三个 sha256，再按 docs/开发说明.md 核对 THIRD-PARTY-NOTICES.txt。
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=v2.0.4
DIR="vendor/engine-$VERSION"
LIB="sherpa-onnx-$VERSION-osx-universal2-static-no-tts-lib"
REPO=https://github.com/k2-fsa/sherpa-onnx

fetch() {   # fetch <sha256> <保存为> <地址>
  local sum=$1 out="$DIR/$2" url=$3
  if [[ ! -f "$out" ]]; then
    echo "下载 $url" >&2
    curl -fL --retry 3 --progress-bar -o "$out.part" "$url"
    mv "$out.part" "$out"
  fi
  if ! echo "$sum  $out" | shasum -a 256 -c - >/dev/null 2>&1; then
    rm -f "$out"
    echo "sha256 不对，已删除：$out" >&2
    exit 1
  fi
}

mkdir -p "$DIR"
fetch 3e54adae580d3a170d18f200d3fcc24da48de33e82570508343f15f412fbccc2 lib.tar.bz2 "$REPO/releases/download/$VERSION/$LIB.tar.bz2"
fetch 584fab7e0a2e5efc2655fcf181f5949bf2fb506fbec0994c042cdf57b3ed277b c-api.h "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/$VERSION/sherpa-onnx/c-api/c-api.h"
fetch 9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6 silero_vad.onnx "$REPO/releases/download/asr-models/silero_vad.onnx"
if [[ ! -d "$DIR/lib" ]]; then
  rm -rf "$DIR/unpack"
  mkdir "$DIR/unpack"
  tar -xjf "$DIR/lib.tar.bz2" -C "$DIR/unpack"
  mv "$DIR/unpack/$LIB/lib" "$DIR/lib"
  rm -rf "$DIR/unpack"
fi
echo "$DIR"
