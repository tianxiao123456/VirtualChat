#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
dir="$(mktemp -d /tmp/virtualchat-asr-switch.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
app="$dir/SwitchRegression.app";mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/local-asr"
ln -s "$PWD/Resources/local-asr/runtime" "$app/Contents/Resources/local-asr/runtime"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleExecutable</key><string>SwitchRegression</string><key>CFBundleIdentifier</key><string>studio.virtualchat.asr-switch-regression</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
say -v Tingting -o "$dir/zh.aiff" '你好请帮我打开语音通话'
say -v Samantha -o "$dir/en.aiff" 'Hello please open the voice call'
say -v Samantha -o "$dir/number.aiff" 'The room number is zero one two three'
for f in zh en number; do afconvert -f WAVE -d LEI16@16000 -c 1 "$dir/$f.aiff" "$dir/$f.wav"; done
xcrun swiftc -O -swift-version 5 -parse-as-library Sources/LocalASRSession.swift Sources/ASRRefinement.swift Sources/CallInputDSP.swift Tests/ASRReliability/Switch.swift -o "$app/Contents/MacOS/SwitchRegression"
"$app/Contents/MacOS/SwitchRegression" "$dir/zh.wav" "$dir/en.wav" "$dir/number.wav"
