#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/virtualchat-history.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library Sources/APICredentialFiles.swift Sources/ChatAPI.swift Sources/HistoryWindow.swift Tests/HistoryWindow/Smoke.swift -o "$tmp/window"
"$tmp/window"
