#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 Sources/StudioNotifications.swift Tests/StudioNotifications/Smoke.swift -parse-as-library -o "$d/test"
"$d/test"
