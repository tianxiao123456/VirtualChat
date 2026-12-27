#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/{VoiceEngine,CustomVoice,CallVoiceSession,LocalSystemSpeechWriter}.swift Tests/DuplexModel/Cooperative.swift -o "$d/test"
"$d/test" "$PWD/Tests/DuplexModel/cooperative_worker.py"
