#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
xcrun swiftc -swift-version 5 Sources/LongSpeech.swift Sources/VoiceEngine.swift Sources/CustomVoice.swift Tests/LongSpeech/Smoke.swift -o "$temp/LongSpeechSmoke"
"$temp/LongSpeechSmoke"
