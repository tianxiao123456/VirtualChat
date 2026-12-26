#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
/usr/bin/xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -O -parse-as-library Sources/WorkPersona.swift Tests/WorkPersona/Smoke.swift -o "$temp/work-persona"
"$temp/work-persona"
