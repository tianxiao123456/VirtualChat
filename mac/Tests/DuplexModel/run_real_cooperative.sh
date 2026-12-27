#!/bin/bash
# Actual local e4 runtime, no microphone, real API or audible playback.
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/{VoiceEngine,CustomVoice,CallVoiceSession,LocalSystemSpeechWriter}.swift Tests/DuplexModel/RealCooperative.swift -o "$d/test"
"$d/test" "$PWD/Resources/voice-setup/call_voice_worker.py"
