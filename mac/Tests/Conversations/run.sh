#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/virtualchat-conversation-build.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/APICredentialFiles.swift Sources/ChatAPI.swift Sources/ConversationStore.swift Tests/Conversations/StoreTests.swift -o "$tmp/store-tests"
"$tmp/store-tests"
