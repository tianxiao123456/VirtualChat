#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/CallAudioCues.swift Tests/CallAudio/Smoke.swift -o "$tmp/smoke"
"$tmp/smoke" "$PWD/Resources/CallSounds"
