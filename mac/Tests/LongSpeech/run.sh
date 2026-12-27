#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
xcrun swiftc -swift-version 5 Sources/LongSpeech.swift Sources/VoiceEngine.swift Sources/CustomVoice.swift Tests/LongSpeech/Smoke.swift -o "$temp/LongSpeechSmoke"
"$temp/LongSpeechSmoke"
