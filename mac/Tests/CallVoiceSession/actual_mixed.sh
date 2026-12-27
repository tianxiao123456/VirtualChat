#!/bin/bash
# Opt-in synthetic test on the user's existing voice runtime. No microphone.
set -eu
cd "$(dirname "$0")/../.."
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/{VoiceEngine,CustomVoice,CallVoiceSession,LocalSystemSpeechWriter}.swift Tests/CallVoiceSession/ActualMixedRegression.swift -o "$d/test"
"$d/test" "$PWD/Resources/voice-setup/call_voice_worker.py"
