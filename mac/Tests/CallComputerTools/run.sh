#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library \
  Sources/APICredentialFiles.swift Sources/ChatAPI.swift Sources/CustomVoice.swift Sources/VoiceEngine.swift \
  Sources/LongSpeech.swift Sources/GoogleTTS.swift Sources/GoogleTTSRouting.swift Sources/VoiceSetup.swift Sources/VoiceCallCore.swift Sources/CallSpeechSegmenter.swift Sources/CallPromptContext.swift Sources/CallLatency.swift \
  Sources/LocalASRSession.swift Sources/ASRRefinement.swift Sources/CallInputDSP.swift Sources/CallStreamingAPI.swift Sources/CallAudioCues.swift Sources/ModernCallSpeech.swift \
  Sources/CallVoiceSession.swift Sources/LocalSystemSpeechWriter.swift Sources/StudioNotifications.swift \
  Sources/WorkComputer.swift Sources/WorkProtocol.swift Sources/CallComputerTools.swift \
  Tests/CallComputerTools/Smoke.swift -o "$d/call-computer"
"$d/call-computer"
