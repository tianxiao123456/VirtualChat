#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/CallSpeechSegmenter.swift Tests/VoiceCall/NaturalStreamingPieces.swift -o "$d/pieces"
"$d/pieces"
