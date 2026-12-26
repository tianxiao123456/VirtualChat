#!/bin/zsh
set -eu
cd "${0:A:h}"
ROOT="$PWD"
BUILD="$ROOT/build"
APP="$BUILD/VirtualChat.app"
mkdir -p "$BUILD" "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>VirtualChat</string>
<key>CFBundleDisplayName</key><string>VirtualChat</string>
<key>CFBundleExecutable</key><string>VirtualChatCompanion</string>
<key>CFBundleIdentifier</key><string>org.virtualchat.app.companion</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>zh-Hant</string><string>en</string><string>ja</string><string>fr</string><string>ko</string><string>de</string></array>
<key>CFBundleShortVersionString</key><string>2.2.0</string>
<key>CFBundleVersion</key><string>17</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>你主动点击语音输入时访问麦克风，仅用于本机转写，不保存录音或自动发送。</string>
<key>NSSpeechRecognitionUsageDescription</key><string>仅在你主动语音输入时使用本机中文语音识别，不上传录音或自动发送。</string>
<key>CFBundleIconFile</key><string>VirtualChat.icns</string>
<key>NSHumanReadableCopyright</key><string>个人同人 AI 陪聊工具，独立应用</string>
</dict></plist>
PLIST
/usr/bin/ditto "$ROOT/Resources" "$APP/Contents/Resources"
if [[ -f "$ROOT/Resources/VirtualChat.icns" ]]; then cp "$ROOT/Resources/VirtualChat.icns" "$APP/Contents/Resources/"; fi
/usr/bin/xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -O -parse-as-library "$ROOT"/Sources/*.swift -o "$BUILD/VirtualChatCompanion-arm64"
/usr/bin/xcrun swiftc -swift-version 5 -target x86_64-apple-macos14.0 -O -parse-as-library "$ROOT"/Sources/*.swift -o "$BUILD/VirtualChatCompanion-x86_64"
/usr/bin/lipo -create "$BUILD/VirtualChatCompanion-arm64" "$BUILD/VirtualChatCompanion-x86_64" -output "$APP/Contents/MacOS/VirtualChatCompanion"
chmod +x "$APP/Contents/MacOS/VirtualChatCompanion"
/usr/bin/xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -O -parse-as-library "$ROOT/Sources/WorkFiles.swift" "$ROOT/Sources/WorkSandboxWire.swift" "$ROOT/Helpers/WorkSandboxMain.swift" -o "$BUILD/VirtualChatWorkFileHelper-arm64"
/usr/bin/xcrun swiftc -swift-version 5 -target x86_64-apple-macos14.0 -O -parse-as-library "$ROOT/Sources/WorkFiles.swift" "$ROOT/Sources/WorkSandboxWire.swift" "$ROOT/Helpers/WorkSandboxMain.swift" -o "$BUILD/VirtualChatWorkFileHelper-x86_64"
/usr/bin/lipo -create "$BUILD/VirtualChatWorkFileHelper-arm64" "$BUILD/VirtualChatWorkFileHelper-x86_64" -output "$APP/Contents/Helpers/VirtualChatWorkFileHelper"
chmod +x "$APP/Contents/Helpers/VirtualChatWorkFileHelper"
/usr/bin/codesign --force --sign - "$APP/Contents/Helpers/VirtualChatWorkFileHelper"
/usr/bin/codesign --verify --strict "$APP/Contents/Helpers/VirtualChatWorkFileHelper"
/usr/bin/plutil -lint "$APP/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$APP"
/usr/bin/codesign --verify --strict "$APP"
echo "$APP"
