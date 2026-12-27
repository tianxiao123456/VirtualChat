#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
mkdir "$d/Sources"
for name in APICredentialFiles ChatAPI CustomVoice VoiceEngine LongSpeech GoogleTTS GoogleTTSRouting VoiceSetup VoiceCallCore CallSpeechSegmenter CallPromptContext CallLatency LocalASRSession ASRRefinement CallInputDSP CallStreamingAPI CallAudioCues ModernCallSpeech CallVoiceSession LocalSystemSpeechWriter StudioNotifications WorkComputer WorkProtocol CallComputerTools; do cp "Sources/$name.swift" "$d/Sources/"; done
cp Tests/VoiceCall/NaturalLongTurn.swift "$d/"
cd "$d"
xcrun swiftc -swift-version 5 -parse-as-library Sources/*.swift NaturalLongTurn.swift -o test
./test
