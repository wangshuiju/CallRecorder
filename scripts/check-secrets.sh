#!/bin/bash
# 检查私钥和 .env 没有混进 git 或要发布的文件。有就报错退出，不显示内容。
# 用法：scripts/check-secrets.sh <.env 路径> [安装包.dmg | 更新包.zip | 其它文件]…
set -euo pipefail
cd "$(dirname "$0")/.."
ENV_FILE=$1; shift
T=$(mktemp -d)
MOUNTED=""
trap '[[ -z "$MOUNTED" ]] || hdiutil detach "$MOUNTED" >/dev/null; rm -rf "$T"' EXIT
BAD=0
key() { sed -n 's/^SPARKLE_PRIVATE_KEY=//p' "$ENV_FILE"; }
[[ -n "$(key)" ]] || { echo "$ENV_FILE 里没有私钥" >&2; exit 1; }
leak() { echo "停：$1" >&2; BAD=1; }
scan() {   # scan <名称> <目录>：目录里不能有 .env，也不能有私钥
  [[ -z $(find "$2" -name '.env*' -print -quit) ]] || leak "$1 里有 .env 文件"
  ! grep -rqaF -f <(key) "$2" || leak "$1 里有私钥"
}
[[ -z $(git ls-files -- '.env*' '**/.env*') ]] || leak "git 里有 .env 文件"
! git grep -qaF -f <(key) || leak "git 已跟踪的文件里有私钥"
for F in "$@"; do
  mkdir "$T/x"
  case "$F" in
    *.dmg) hdiutil attach "$F" -mountpoint "$T/x" -nobrowse -readonly -quiet; MOUNTED="$T/x"; scan "$F" "$T/x"; hdiutil detach "$T/x" -quiet; MOUNTED="" ;;
    *.zip) ditto -x -k "$F" "$T/x"; scan "$F" "$T/x" ;;
    *) cp "$F" "$T/x/"; scan "$F" "$T/x" ;;
  esac
  rm -rf "$T/x"
done
[[ $BAD == 0 ]] && echo "检查通过：git 和 $# 个发布文件里没有私钥和 .env"
