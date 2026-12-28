#!/bin/zsh
set -eu
cd "${0:A:h}"
ROOT="$PWD"
BUILD="${VIRTUALCHAT_BUILD_DIR:-$ROOT/build}"
SIGN_IDENTITY="${VIRTUALCHAT_SIGN_IDENTITY:--}"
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
<key>CFBundleShortVersionString</key><string>2.6.13</string>
<key>CFBundleVersion</key><string>40</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>你主动使用语音输入或开始语音通话时访问麦克风，仅用于本机转写，不保存或上传录音。</string>
<key>NSSpeechRecognitionUsageDescription</key><string>仅在你主动语音输入或开始语音通话时使用设备端语音识别，不上传录音。</string>
<key>CFBundleIconFile</key><string>VirtualChat.icns</string>
<key>NSHumanReadableCopyright</key><string>AI 陪聊工具，独立应用</string>
</dict></plist>
PLIST
/usr/bin/ditto "$ROOT/Resources" "$APP/Contents/Resources"
# Testing Python resources must not introduce cache files into the signed app.
/usr/bin/find "$APP/Contents/Resources" -type d -name __pycache__ -prune -exec /bin/rm -rf {} +
# Optional native ASR bundle: if runtime is present, require all its files and
# check each nested Mach-O signature before signing the enclosing app.
if [[ -d "$ROOT/Resources/local-asr/runtime" ]]; then
    runtime="$APP/Contents/Resources/local-asr/runtime"
    for f in virtualchat-asr virtualchat-refine libsherpa-onnx-c-api.dylib libonnxruntime.dylib; do
        [[ -f "$runtime/$f" ]] || exit 1
        /usr/bin/codesign --verify --strict "$runtime/$f"
        archs="$(/usr/bin/lipo -archs "$runtime/$f")"
        [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || exit 1
    done
    [[ -s "$runtime/model.int8.onnx" && -s "$runtime/tokens.txt" && -s "$runtime/silero_vad.int8.onnx" && -s "$runtime/Silero-VAD-LICENSE.txt" ]] || exit 1
    # Pinned, official small zh/en streaming transducer assets; neither
    # alternate chunk variants nor training/test audio are bundled.
    bilingual="$runtime/bilingual"
    [[ -s "$bilingual/LICENSE.txt" && -s "$bilingual/manifest.json" ]] || exit 1
    (cd "$bilingual" && /usr/bin/shasum -a 256 -c - <<'SHA256'
db6f51551762e40e549166fe041ea3e45464370b595e9ad23f06478ec3794fbb  encoder.int8.onnx
89be509a83175261695bdef5fd1c7b9ab1129a663d1284e7ba9f8507b21e0906  decoder.onnx
bdda356d6f9b8c2d7cee9ee0e26075fa537490f7fd06520be408d287073667b9  joiner.int8.onnx
a8e0e4ec53810e433789b54a5c0134a7eaa2ffca595a6334d54c00da858841d3  tokens.txt
cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30  LICENSE.txt
SHA256
    )
    (cd "$runtime" && /usr/bin/shasum -a 256 -c - <<'SHA256'
5790621cc927955e6879ef8fe6d533c784e51aa1e2c9c1558f0af30aa488e8c7  virtualchat-refine
c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51  refine/model.int8.onnx
f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc  refine/tokens.txt
43e61671aac902b3b60ca4f86f66c0e2b682f1326140ff3a7a7f602b184d8f91  refine/SenseVoiceSmall-MODEL-LICENSE.md
221c6df10b0931a5629adad671ea48fb7747e034c414b6d2bfa275bc3dd4ea17  refine/CONVERTER-LICENSE.txt
f633c90904bab70929c4d1bfe9df894c09dceaeadcd97c8b043b159842e07085  refine/ATTRIBUTION.txt
24a5ab1d8601848b9acc75bcb296e11521d0029822ec9387fc634cb79bf6afaa  refine/manifest.json
SHA256
    )
fi
dsp="$APP/Contents/Resources/call-input-dsp/libvc_input_dsp.dylib"
/usr/bin/codesign --verify --strict "$dsp"
archs="$(/usr/bin/lipo -archs "$dsp")"; [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
(cd "${dsp:h}" && echo 'ab1373075c51003e66ae57652603df9d808d874fff1fdd71d09158a90059fa72  libvc_input_dsp.dylib' | /usr/bin/shasum -a 256 -c -)
if [[ -f "$ROOT/Resources/VirtualChat.icns" ]]; then cp "$ROOT/Resources/VirtualChat.icns" "$APP/Contents/Resources/"; fi
/usr/bin/xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -O -parse-as-library "$ROOT"/Sources/*.swift -o "$BUILD/VirtualChatCompanion-arm64"
/usr/bin/xcrun swiftc -swift-version 5 -target x86_64-apple-macos14.0 -O -parse-as-library "$ROOT"/Sources/*.swift -o "$BUILD/VirtualChatCompanion-x86_64"
/usr/bin/lipo -create "$BUILD/VirtualChatCompanion-arm64" "$BUILD/VirtualChatCompanion-x86_64" -output "$APP/Contents/MacOS/VirtualChatCompanion"
chmod +x "$APP/Contents/MacOS/VirtualChatCompanion"
/usr/bin/xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -O -parse-as-library "$ROOT/Sources/WorkFiles.swift" "$ROOT/Sources/WorkSandboxWire.swift" "$ROOT/Helpers/WorkSandboxMain.swift" -o "$BUILD/VirtualChatWorkFileHelper-arm64"
/usr/bin/xcrun swiftc -swift-version 5 -target x86_64-apple-macos14.0 -O -parse-as-library "$ROOT/Sources/WorkFiles.swift" "$ROOT/Sources/WorkSandboxWire.swift" "$ROOT/Helpers/WorkSandboxMain.swift" -o "$BUILD/VirtualChatWorkFileHelper-x86_64"
/usr/bin/lipo -create "$BUILD/VirtualChatWorkFileHelper-arm64" "$BUILD/VirtualChatWorkFileHelper-x86_64" -output "$APP/Contents/Helpers/VirtualChatWorkFileHelper"
chmod +x "$APP/Contents/Helpers/VirtualChatWorkFileHelper"
/usr/bin/codesign --force --sign "$SIGN_IDENTITY" "$APP/Contents/Helpers/VirtualChatWorkFileHelper"
/usr/bin/codesign --verify --strict "$APP/Contents/Helpers/VirtualChatWorkFileHelper"
/usr/bin/plutil -lint "$APP/Contents/Info.plist"
/usr/bin/codesign --force --sign "$SIGN_IDENTITY" "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "Local ad-hoc build. macOS privacy permissions may need to be granted again after rebuilding." >&2
fi
echo "$APP"
