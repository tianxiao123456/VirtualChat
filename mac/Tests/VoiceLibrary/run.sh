#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
BIN="$(mktemp -d "${TMPDIR:-/tmp}/virtualchat-library-tests.XXXXXX")"
trap 'rm -rf "$BIN"' EXIT
/usr/bin/xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library Sources/StudioStyle.swift Sources/StudioTone.swift Sources/BackgroundSettings.swift Sources/CustomMark.swift Sources/MarkSettings.swift Sources/ChatAPI.swift Sources/APICredentialFiles.swift Sources/VoiceLibrary.swift Tests/VoiceLibrary/VoiceLibraryTests.swift -o "$BIN/VoiceLibraryTests"
"$BIN/VoiceLibraryTests"
