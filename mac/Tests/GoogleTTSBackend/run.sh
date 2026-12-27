#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d);trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -D GOOGLE_TTS_TEST -parse-as-library Sources/ChatAPI.swift Sources/GoogleTTS.swift Sources/APICredentialFiles.swift Tests/GoogleTTSBackend/Smoke.swift -o "$d/test"
"$d/test"
