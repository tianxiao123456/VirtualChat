#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/{ChatAPI,APICredentialFiles,APIExtras,SavedAPIProfiles}.swift Tests/ModelEfforts/Smoke.swift -o "$tmp/test"
"$tmp/test"
