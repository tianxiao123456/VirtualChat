#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
BIN="$(mktemp -d "${TMPDIR:-/tmp}/virtualchat-library-tests.XXXXXX")"
trap 'rm -rf "$BIN"' EXIT
/usr/bin/xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library Sources/StudioStyle.swift Sources/BackgroundSettings.swift Sources/VoiceLibrary.swift Tests/VoiceLibrary/VoiceLibraryTests.swift -o "$BIN/VoiceLibraryTests"
"$BIN/VoiceLibraryTests"
