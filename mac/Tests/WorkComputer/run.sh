#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
/usr/bin/xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library Sources/WorkComputer.swift Tests/WorkComputer/Smoke.swift -o "$tmp/smoke"
"$tmp/smoke"
