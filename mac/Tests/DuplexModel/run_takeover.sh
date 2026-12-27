#!/bin/bash
# Real local e4 + loopback-only SSE + volume-zero AVAudioPlayer.
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
mkdir "$d/Sources"
for name in APICredentialFiles ChatAPI CustomVoice VoiceEngine LongSpeech GoogleTTS GoogleTTSRouting VoiceSetup VoiceCallCore CallSpeechSegmenter CallPromptContext CallLatency LocalASRSession ASRRefinement CallInputDSP CallStreamingAPI CallAudioCues ModernCallSpeech CallVoiceSession LocalSystemSpeechWriter StudioNotifications WorkComputer WorkProtocol CallComputerTools; do
  cp "Sources/$name.swift" "$d/Sources/"
done
cp Tests/DuplexModel/RealTakeover.swift "$d/"
xcrun swiftc -swift-version 5 -parse-as-library "$d/Sources/"*.swift "$d/RealTakeover.swift" -o "$d/takeover"
python3 -u Tests/DuplexModel/takeover_loopback.py "$d/takeover" "$PWD/Resources/voice-setup/call_voice_worker.py"
