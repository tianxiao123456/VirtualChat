#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
out="$(mktemp -d /tmp/virtualchat-itn.XXXXXX)"
trap 'rm -rf "$out"' EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library Sources/LocalASRSession.swift Sources/ASRRefinement.swift Sources/CallInputDSP.swift Tests/ASRNumberFormatter/Smoke.swift -o "$out/itn"
"$out/itn"
