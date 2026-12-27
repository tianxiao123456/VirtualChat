#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d);trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -O -parse-as-library Sources/ASRRefinement.swift Tests/ASRRefinement/Smoke.swift -o "$d/mock"
"$d/mock"
/usr/bin/say -v Tingting -o "$d/phrase.aiff" '你好请帮我打开语音通话'
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$d/phrase.aiff" "$d/phrase.wav"
xcrun swiftc -swift-version 5 -O -parse-as-library Sources/ASRRefinement.swift Tests/ASRRefinement/Real.swift -o "$d/real"
"$d/real" "$PWD/Resources/local-asr/runtime" "$d/phrase.wav"
