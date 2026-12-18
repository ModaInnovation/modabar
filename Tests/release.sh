#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
: "${MODABAR_PREBUILT:?请提供待签名的编译产物}"
: "${MODABAR_SIGNING_DIR:?请提供临时签名目录}"
[[ "$MODABAR_PREBUILT" == /* && "$MODABAR_SIGNING_DIR" == /* ]]
work=$(mktemp -d "$PWD/.build/rehearsal.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp -R Scripts Resources build.sh "$work/"
mkdir -p "$work/.build" "$work/keys"
if [[ -f .build/Sparkle-2.11.0.tar.xz ]]; then
    cp .build/Sparkle-2.11.0.tar.xz "$work/.build/"
fi
cd "$work"
export MODABAR_OUTPUT_DIR="$work/output"
plist=Resources/Info.plist
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
feed=$(plutil -extract SUFeedURL raw "$plist")
[[ "$feed" == 'https://github.com/ModaInnovation/modabar/releases/latest/download/appcast.xml' ]]
[[ $(plutil -extract SUPublicEDKey raw "$plist" | base64 -D | wc -c) -eq 32 ]]
for field in SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
    [[ $(plutil -extract "$field" raw "$plist") == true ]]
done
bash Scripts/release-version.sh "v$version" --first
public_key=$(swift -e 'import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: "keys/sparkle.ed25519"))
print(key.publicKey.rawRepresentation.base64EncodedString())')
plutil -replace SUPublicEDKey -string "$public_key" "$plist"
./build.sh
resources="$MODABAR_OUTPUT_DIR/modaBar.app/Contents/Resources"
for strings in en.lproj/Localizable.strings en.lproj/InfoPlist.strings zh-Hans.lproj/InfoPlist.strings; do
    plutil -lint -s "$resources/$strings"
    cmp "Resources/$strings" "$resources/$strings"
done
export MODABAR_SIGNING_DIR="$work/keys"
bash Scripts/appcast.sh
xml="$MODABAR_OUTPUT_DIR/appcast.xml"
expected="https://github.com/ModaInnovation/modabar/releases/download/v$version/modaBar-$version-arm64.dmg"
[[ $(xmllint --nonet --xpath 'string(/rss/channel/item/enclosure/@url)' "$xml") == "$expected" ]]

reject() {
    if bash Scripts/release-version.sh "$@" >/dev/null 2>&1; then
        echo "意外接受了无效发布参数 $1。" >&2
        exit 1
    fi
}
next="v$((${version%%.*} + 1)).0.0"
reject "$next" --first
reject v1.2.3-beta "$xml"
reject "v$version" "$xml"
reject v0.0.0 "$xml"
sed 's/<title>modaBar<\/title>/<title>changed<\/title>/' "$xml" > "$work/changed.xml"
reject "$next" "$work/changed.xml"
openssl rand -base64 32 | tr -d '\n' > "$work/sparkle.ed25519"
MODABAR_SIGNING_DIR="$work" reject "$next" "$xml"
bash Scripts/release-version.sh "$next" "$xml"
[[ $(plutil -extract CFBundleVersion raw "$plist") == "$((build + 1))" ]]
[[ $(plutil -extract CFBundleShortVersionString raw "$plist") == "${next#v}" ]]
plutil -replace CFBundleVersion -string "$((build + 3))" "$plist"
bash Scripts/release-version.sh "$next" "$xml"
[[ $(plutil -extract CFBundleVersion raw "$plist") == "$((build + 3))" ]]
echo "已验证签名、安装包、首发、升级及版本回退保护。"
