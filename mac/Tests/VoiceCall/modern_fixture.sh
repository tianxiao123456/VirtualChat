#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
/usr/bin/say -v Tingting -o "$dir/chinese.aiff" "你好，今天的天气很好。"
/usr/bin/xcrun swiftc -swift-version 5 -parse-as-library Sources/APICredentialFiles.swift Sources/ChatAPI.swift Sources/CustomVoice.swift Sources/VoiceEngine.swift Sources/LongSpeech.swift Sources/GoogleTTS.swift Sources/GoogleTTSRouting.swift Sources/VoiceSetup.swift Sources/VoiceCallCore.swift Sources/CallSpeechSegmenter.swift Sources/WorkComputer.swift Sources/WorkProtocol.swift Sources/CallComputerTools.swift Sources/CallPromptContext.swift Sources/LocalASRSession.swift Sources/ASRRefinement.swift Sources/CallInputDSP.swift Sources/CallLatency.swift Sources/CallStreamingAPI.swift Sources/CallAudioCues.swift Sources/ModernCallSpeech.swift Sources/CallVoiceSession.swift Sources/LocalSystemSpeechWriter.swift Sources/StudioNotifications.swift Tests/VoiceCall/ModernSpeechFixture.swift -o "$dir/modern-speech-test"
"$dir/modern-speech-test" "$dir/chinese.aiff"
