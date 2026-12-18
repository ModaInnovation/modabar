#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
output_dir="${MODABAR_OUTPUT_DIR:-$HOME/agent-output/apps/modaBar}"
signing_dir=$(git config --local --get modabar.signingDir 2>/dev/null || true)
signing_dir="${MODABAR_SIGNING_DIR:-${signing_dir:-$HOME/agent-output/secrets/modaBar/build}}"
identity="${MODABAR_SIGN_IDENTITY:-}"
if [[ -z "$identity" && ! -f "$signing_dir/identity.sha1" ]]; then
    echo "首次构建请先运行 ./setup-signing.sh。" >&2
    exit 1
fi
mkdir -p "$output_dir"
work=$(mktemp -d "$output_dir/.modaBar.XXXXXX")
trap 'rm -rf "$work"' EXIT
sparkle=$(bash Scripts/sparkle.sh)
trap 'rm -rf "$work" "$sparkle"' EXIT
app="$work/disk/modaBar.app"
icons="$work/modaBar.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks" "$icons"
executable="$app/Contents/MacOS/modaBar"
if [[ -n "${MODABAR_PREBUILT:-}" ]]; then
    [[ $(lipo -archs "$MODABAR_PREBUILT") == arm64 ]]
    install -m 755 "$MODABAR_PREBUILT" "$executable"
else
    bash Scripts/compile.sh "$sparkle" "$executable"
fi
for size in 16 32 128 256 512; do
    sips -s format png -z "$size" "$size" Resources/modaBar.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -s format png -z "$((size * 2))" "$((size * 2))" Resources/modaBar.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/modaBar.icns"
cp -X Resources/modaBar.png "$app/Contents/Resources/modaBarMark.png"
cp -X Resources/Info.plist "$app/Contents/Info.plist"
cp -X Resources/Outfit.ttf Resources/Outfit-OFL.txt Resources/Coast.jpg "$app/Contents/Resources/"
for locale in en zh-Hans; do
    ditto --noextattr --norsrc "Resources/$locale.lproj" "$app/Contents/Resources/$locale.lproj"
done
ditto --noextattr --norsrc --arch arm64 "$sparkle/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp -X "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
codesign --verify --strict --deep "$app/Contents/Frameworks/Sparkle.framework"
if [[ -n "$identity" ]]; then
    codesign --force --options runtime --timestamp --sign "$identity" "$app"
else
    identity=$(<"$signing_dir/identity.sha1")
    [[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]]
    keychain="$signing_dir/modaBar.keychain-db"
    requirement="identifier \"com.modainnovation.modabar\" and certificate leaf = H\"$identity\""
    (
        security unlock-keychain -p "$(<"$signing_dir/unlock")" "$keychain"
        trap 'security lock-keychain "$keychain"' EXIT
        codesign --force --timestamp=none --keychain "$keychain" --sign "$identity" \
            -r="designated => $requirement" "$app"
    )
    codesign --verify --strict -R="$requirement" "$app"
fi
codesign --verify --strict --deep "$app"
ln -s /Applications "$work/disk/Applications"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="modaBar-$version-arm64.dmg"
hdiutil create -quiet -volname modaBar -srcfolder "$work/disk" -format UDZO -fs HFS+ "$work/$name"
hdiutil verify -quiet "$work/$name"
if [[ -e "$output_dir/modaBar.app" ]]; then
    mv "$output_dir/modaBar.app" "$work/previous.app"
fi
if ! mv "$app" "$output_dir/modaBar.app"; then
    if [[ -d "$work/previous.app" ]]; then mv "$work/previous.app" "$output_dir/modaBar.app"; fi
    exit 1
fi
mv "$work/$name" "$output_dir/$name"
echo "$output_dir/modaBar.app"
echo "$output_dir/$name"
