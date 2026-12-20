#!/bin/bash
# 取自动更新组件 Sparkle（框架和签名工具），放到 vendor/sparkle-<版本>/。核对 sha256，不对就删掉并报错。
# 升级 Sparkle：改版本号和 sha256，核对 THIRD-PARTY-NOTICES.txt，再跑 tests/test-update.sh。
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=2.11.0
SHA=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
DIR="vendor/sparkle-$VERSION"
if [[ ! -d "$DIR" ]]; then
  mkdir -p vendor
  TMP=$(mktemp -d "vendor/.sparkle.XXXX")
  trap 'rm -rf "$TMP"' EXIT
  curl -fL --retry 3 --progress-bar -o "$TMP/sparkle.tar.xz" \
    "https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-$VERSION.tar.xz" >&2
  echo "$SHA  $TMP/sparkle.tar.xz" | shasum -a 256 -c - >/dev/null || { echo "Sparkle 的 sha256 不对" >&2; exit 1; }
  mkdir "$TMP/x"
  tar -xJf "$TMP/sparkle.tar.xz" -C "$TMP/x" ./Sparkle.framework ./bin ./LICENSE
  mv "$TMP/x" "$DIR"
fi
echo "$DIR"
