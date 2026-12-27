#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library Sources/{ChatAPI,Attachments,APICredentialFiles,APIExtras,SavedAPIProfiles,GoogleTTS,GoogleTTSRouting,VoiceSetup,VoiceCallCore,CallSpeechSegmenter,CustomVoice,VoiceEngine,LongSpeech,CallPromptContext,CallLatency,LocalASRSession,ASRRefinement,CallInputDSP,CallStreamingAPI,CallAudioCues,ModernCallSpeech,CallVoiceSession,LocalSystemSpeechWriter,StudioNotifications,WorkComputer,WorkProtocol,CallComputerTools}.swift Tests/APICredentialFiles/Smoke.swift -o "$tmp/test"
"$tmp/test"
