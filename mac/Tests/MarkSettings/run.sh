#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/CustomMark.swift Sources/ChatAPI.swift Sources/APICredentialFiles.swift Sources/StudioStyle.swift Sources/StudioTone.swift Sources/BackgroundSettings.swift Sources/MarkSettings.swift Tests/MarkSettings/Smoke.swift -o "$tmp/mark-smoke"
"$tmp/mark-smoke"
