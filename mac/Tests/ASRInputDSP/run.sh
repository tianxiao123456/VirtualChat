#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d);trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -O -parse-as-library Sources/CallInputDSP.swift Tests/ASRInputDSP/Smoke.swift -o "$d/dsp"
"$d/dsp" "$PWD/Resources/call-input-dsp/libvc_input_dsp.dylib"
