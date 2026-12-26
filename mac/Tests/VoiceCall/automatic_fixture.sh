#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
/usr/bin/say -v Tingting -o "$dir/chinese.aiff" "你好，今天的天气很好。"
/usr/bin/xcrun swiftc -swift-version 5 -parse-as-library Sources/APICredentialFiles.swift Sources/ChatAPI.swift Sources/CustomVoice.swift Sources/VoiceEngine.swift Sources/LongSpeech.swift Sources/VoiceCallCore.swift Sources/ModernCallSpeech.swift Sources/CallVoiceSession.swift Sources/LocalSystemSpeechWriter.swift Sources/StudioNotifications.swift Tests/VoiceCall/AutomaticTurnFixture.swift -o "$dir/auto-turn-test"
"$dir/auto-turn-test" "$dir/chinese.aiff"
