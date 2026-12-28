#!/bin/zsh
# Opt-in only. Run from a trusted test host with Calculator and TextEdit closed.
set -eu
cd "${0:A:h}/../.."
tmp="$(mktemp -d)"
trap '/bin/rm -rf "$tmp"' EXIT
sources=(Sources/*.swift)
xcrun swiftc -swift-version 5 -parse-as-library -j 4 \
    ${sources:#Sources/App.swift} Tests/WorkMode/Native.swift -o "$tmp/check"
"$tmp/check"
