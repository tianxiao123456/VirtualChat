#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/VoiceEngine.swift Sources/CallVoiceSession.swift Tests/CallVoiceSession/Smoke.swift -o "$d/test"
"$d/test" "$PWD/Tests/CallVoiceSession/fixture_worker.py"
