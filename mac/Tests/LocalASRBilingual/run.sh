#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
dir="$(mktemp -d /tmp/virtualchat-bilingual.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
app="$dir/BilingualSmoke.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/local-asr"
ln -s "$PWD/Resources/local-asr/runtime" "$app/Contents/Resources/local-asr/runtime"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleExecutable</key><string>BilingualSmoke</string><key>CFBundleIdentifier</key><string>studio.virtualchat.bilingual-fixture</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
say -v Tingting -o "$dir/zh.aiff" '你好请帮我打开语音通话'
say -v Samantha -o "$dir/en.aiff" 'Hello please open the voice call'
say -v Samantha -o "$dir/number.aiff" 'The room number is zero one two three'
say -v Tingting -o "$dir/zh-number.aiff" '今年是二零二六年'
say -v Tingting -o "$dir/zh-code.aiff" '验证码是零一二三'
for f in zh en number zh-number zh-code; do afconvert -f WAVE -d LEI16@16000 -c 1 "$dir/$f.aiff" "$dir/$f.wav"; done
xcrun swiftc -O -swift-version 5 -parse-as-library Sources/LocalASRSession.swift Sources/ASRRefinement.swift Sources/CallInputDSP.swift Tests/LocalASRBilingual/Smoke.swift -o "$app/Contents/MacOS/BilingualSmoke"
"$app/Contents/MacOS/BilingualSmoke" "$dir/zh.wav" "$dir/en.wav" "$dir/number.wav" "$dir/zh-number.wav" "$dir/zh-code.wav"
