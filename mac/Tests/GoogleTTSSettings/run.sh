#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d);trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/GoogleTTSSettingsView.swift Sources/AppLanguage.swift Tests/GoogleTTSSettings/Mock.swift Tests/GoogleTTSSettings/Smoke.swift -o "$d/test"
"$d/test"
