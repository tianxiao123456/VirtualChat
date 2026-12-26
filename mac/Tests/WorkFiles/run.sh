#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
/usr/bin/xcrun swiftc -swift-version 5 Sources/WorkFiles.swift Tests/WorkFiles/Smoke.swift -o "$TMP_DIR/smoke"
"$TMP_DIR/smoke"
