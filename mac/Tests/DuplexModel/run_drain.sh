#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/{VoiceEngine,CustomVoice,CallVoiceSession,LocalSystemSpeechWriter}.swift Tests/DuplexModel/Drain.swift -o "$d/drain"
"$d/drain" "$PWD/Tests/CallVoiceSession/fixture_worker.py"
