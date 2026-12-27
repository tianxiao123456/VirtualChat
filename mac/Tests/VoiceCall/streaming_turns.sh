#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library $(find Sources -name '*.swift' ! -name App.swift) Tests/VoiceCall/StreamingTurns.swift -o "$d/test"
"$d/test"
