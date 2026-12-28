#!/bin/zsh
# Produce a local disk image. No signing credentials, upload or installation required.
set -eu
cd "${0:A:h}"
out="$PWD/build/dmg"
mkdir -p "$out"
tmp="$(mktemp -d "$out/.stage.XXXXXXXX")"
trap '/bin/rm -rf "$tmp"' EXIT
if (( $# == 0 )); then
    VIRTUALCHAT_BUILD_DIR="$tmp/build" ./build-mac.sh
    app="$tmp/build/VirtualChat.app"
elif (( $# == 1 )); then
    app="${1:A}"
else
    echo "Usage: ./package-mac.sh [path/to/VirtualChat.app]" >&2
    exit 2
fi
info="$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$info")" == org.virtualchat.app.companion ]]
version="$(plutil -extract CFBundleShortVersionString raw "$info")"
build="$(plutil -extract CFBundleVersion raw "$info")"
[[ "$version" == <->.<->.<-> && "$build" == <-> ]]
image="$out/VirtualChat-$version-$build.dmg"
if [[ -e "$image" || -L "$image" ]]; then
    echo "Image already exists. Increase CFBundleVersion for a new build: $image" >&2
    exit 1
fi
codesign --verify --deep --strict "$app"
for exe in MacOS/VirtualChatCompanion Helpers/VirtualChatWorkFileHelper; do
    archs=" $(/usr/bin/lipo -archs "$app/Contents/$exe") "
    [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]]
done
mkdir "$tmp/volume"
ditto "$app" "$tmp/volume/VirtualChat.app"
codesign --verify --deep --strict "$tmp/volume/VirtualChat.app"
ln -s /Applications "$tmp/volume/Applications"
cat > "$tmp/volume/安装和更新.txt" <<'GUIDE'
VirtualChat · 本地测试版 · macOS 14 或更高版本

首次安装
将 VirtualChat.app 拖入 Applications，再从应用程序文件夹打开。
本地合成声库需另行安装。此镜像不含你的 API 密钥、聊天记录或离线声库安装包。

更新已有安装
先退出旧版。若旧版在 ~/Applications，请在访达按 ⇧⌘G 前往该目录，
拖入新版替换原应用，避免同时安装两份。用户数据与已安装的声库独立保存。

辅助功能
此测试版未经 Apple 公证，重新构建可能需要再次授权。仅在需要电脑操作时，
到系统设置 → 隐私与安全性 → 辅助功能，移除旧条目后添加所安装的应用。
返回应用后，工作和通话会同步系统授权。通话的电脑操作开关和目标仍须单独选择。
GUIDE
hdiutil create -quiet -srcfolder "$tmp/volume" -volname "VirtualChat $version" \
    -fs HFS+ -format UDZO "$tmp/output.dmg"
hdiutil verify -quiet "$tmp/output.dmg"
/bin/mv -n "$tmp/output.dmg" "$image"
(cd "$out" && shasum -a 256 "${image:t}" > "${image:t}.sha256")
echo "$image"
