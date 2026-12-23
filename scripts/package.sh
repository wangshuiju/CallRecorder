#!/bin/bash
# 一条命令出齐发布文件（都在 dist/）：
#   CallRecorder.dmg 和 .sha256     安装包，给新用户。Apple Silicon + Intel 通用
#   update/CallRecorder-<版本>.zip  更新包，给老用户在线升级，已签名
#   update/appcast.xml              更新清单，已签名
# dmg 文件名固定不带版本号，README 可以永久直链（官网从自己的服务器下载）：
#   https://github.com/wangshuiju/CallRecorder/releases/latest/download/CallRecorder.dmg
# 用法：scripts/package.sh [.env 路径]。不写就用主项目目录的 .env（里面是签名私钥，见 docs/开发说明.md「发布」）。
# 更新内容写在 docs/更新内容/<版本>.txt，会显示在用户的更新窗口里。
set -euo pipefail
cd "$(dirname "$0")/.."
ENV_FILE=${1:-$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/.env}
SITE=https://www.wangshuiju.com/downloads/xiaowang-tingting/
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" scripts/Info.plist)
NOTES="docs/更新内容/$VERSION.txt"
# 先查齐再编译，免得编完才报错
[[ -f "$ENV_FILE" ]] || { echo "找不到签名私钥：$ENV_FILE" >&2; exit 1; }
[[ -s "$NOTES" ]] || { echo "请先写更新内容：$NOTES" >&2; exit 1; }
# 在线更新只认构建号。忘了改，老用户收不到新版，所以对照线上的更新清单，不大于就停
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" scripts/Info.plist)
PUBLISHED=$(curl -fsS --max-time 30 "${SITE}appcast.xml" | sed -n 's:.*<sparkle\:version>\([0-9]*\)</sparkle\:version>.*:\1:p' | head -1) || true
[[ -n "$PUBLISHED" ]] || { echo "读不到线上的更新清单 ${SITE}appcast.xml，没法核对构建号" >&2; exit 1; }
(( BUILD > PUBLISHED )) || { echo "构建号 $BUILD 不大于已发布的 ${PUBLISHED}。请改 scripts/Info.plist 的 CFBundleVersion" >&2; exit 1; }

UNIVERSAL=1 ./scripts/build.sh
APP=build/小望听听.app
# 更新地址和安全设置必须是正式的，测试用的本机地址不能混进来
P=$(plutil -convert json -o - "$APP/Contents/Info.plist")
python3 - "$P" "${SITE}appcast.xml" <<'PY'
import json, sys
p = json.loads(sys.argv[1])
want = dict(SUFeedURL=sys.argv[2], SURequireSignedFeed=True, SUVerifyUpdateBeforeExtraction=True, SUAllowsKeyRotationBeforeExtraction=False,
            SUSignedFeedFailureExpirationInterval=0, SURequireFeedBundleIdentifier=True, SUAllowsPackageUpdates=False, SUAllowsAutomaticUpdates=False, SUEnableSystemProfiling=False)
bad = [k for k, v in want.items() if p.get(k) != v] + (['NSAppTransportSecurity'] if 'NSAppTransportSecurity' in p else [])
if bad: sys.exit('Info.plist 里这些项不对：' + '、'.join(bad))
PY

STAGE=build/dmg
DMG="dist/CallRecorder.dmg"
rm -rf "$STAGE" "$DMG" dist/update
mkdir -p "$STAGE" dist
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp scripts/dmg-readme.txt "$STAGE/打不开请看这里.txt"
hdiutil create -volname "小望听听 $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null & JOB=$!
./scripts/make-update.sh "$APP" dist/update "$NOTES" "$ENV_FILE" "$SITE"
wait $JOB
rm -rf "$STAGE"
( cd dist && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )
./scripts/check-secrets.sh "$ENV_FILE" "$DMG" dist/update/*
echo "已生成 ${DMG}（版本 ${VERSION}，$(du -h "$DMG" | cut -f1)）"
xcrun lipo -info "$APP/Contents/MacOS/小望听听"
cat "$DMG.sha256"
