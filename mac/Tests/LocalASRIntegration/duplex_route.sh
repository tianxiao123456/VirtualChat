#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
dir="$(mktemp -d /tmp/virtualchat-duplex-route.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
if [[ $# -eq 1 ]]; then fixture="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
elif [[ $# -eq 0 ]]; then
    /usr/bin/say -v Tingting -o "$dir/fixture.aiff" "你好，请帮我打开语音通话。"
    /usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$dir/fixture.aiff" "$dir/fixture.wav"
    fixture="$dir/fixture.wav"
else echo "Provide at most one 16k mono Mandarin WAV"; exit 2; fi
app="$dir/DuplexRoute.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources/local-asr"
ln -s "$PWD/Resources/local-asr/runtime" "$app/Resources/local-asr/runtime"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>test</string><key>CFBundleIdentifier</key><string>local.virtualchat.duplex-route-smoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
sources=(Sources/APICredentialFiles.swift Sources/ChatAPI.swift Sources/CustomVoice.swift Sources/VoiceEngine.swift Sources/LongSpeech.swift Sources/GoogleTTS.swift Sources/GoogleTTSRouting.swift Sources/VoiceSetup.swift Sources/VoiceCallCore.swift Sources/CallSpeechSegmenter.swift Sources/WorkComputer.swift Sources/WorkProtocol.swift Sources/CallComputerTools.swift Sources/CallPromptContext.swift Sources/CallLatency.swift Sources/CallStreamingAPI.swift Sources/CallAudioCues.swift Sources/ModernCallSpeech.swift Sources/CallVoiceSession.swift Sources/LocalSystemSpeechWriter.swift Sources/StudioNotifications.swift Sources/LocalASR*.swift Sources/ASRRefinement.swift Sources/CallInputDSP.swift)
xcrun swiftc -swift-version 5 -parse-as-library "${sources[@]}" Tests/LocalASRIntegration/DuplexRoute.swift -o "$app/MacOS/test"
"$app/MacOS/test" "$fixture"
