#!/bin/zsh
set -eu
cd "$(dirname "$0")/../.."
dir="$(mktemp -d /tmp/virtualchat-local-asr-int.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
sources=(Sources/APICredentialFiles.swift Sources/ChatAPI.swift Sources/CustomVoice.swift Sources/VoiceEngine.swift Sources/LongSpeech.swift Sources/GoogleTTS.swift Sources/GoogleTTSRouting.swift Sources/VoiceSetup.swift Sources/VoiceCallCore.swift Sources/CallSpeechSegmenter.swift Sources/WorkComputer.swift Sources/WorkProtocol.swift Sources/CallComputerTools.swift Sources/CallPromptContext.swift Sources/CallLatency.swift Sources/CallStreamingAPI.swift Sources/CallAudioCues.swift Sources/ModernCallSpeech.swift Sources/CallVoiceSession.swift Sources/LocalSystemSpeechWriter.swift Sources/StudioNotifications.swift Sources/LocalASR*.swift Sources/ASRRefinement.swift Sources/CallInputDSP.swift)
xcrun swiftc -swift-version 5 -parse-as-library "${sources[@]}" Tests/LocalASRIntegration/Smoke.swift -o "$dir/test"
"$dir/test"
