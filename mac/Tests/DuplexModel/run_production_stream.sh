#!/bin/bash
# Opt-in actual resident local e4 voice + synthetic loopback + silent player.
# Never use user API credentials or microphone. Run serially with other e4 tests.
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
mkdir "$d/Sources"
for name in APICredentialFiles ChatAPI CustomVoice VoiceEngine LongSpeech GoogleTTS GoogleTTSRouting VoiceSetup VoiceCallCore CallSpeechSegmenter CallPromptContext CallLatency LocalASRSession ASRRefinement CallInputDSP CallStreamingAPI CallAudioCues ModernCallSpeech CallVoiceSession LocalSystemSpeechWriter StudioNotifications WorkComputer WorkProtocol CallComputerTools; do
  cp "Sources/$name.swift" "$d/Sources/"
done
cp Tests/DuplexModel/RealStreamingPlayback.swift "$d/"
xcrun swiftc -swift-version 5 -parse-as-library "$d/Sources/"*.swift "$d/RealStreamingPlayback.swift" -o "$d/playback"
python3 -u Tests/DuplexModel/real_loopback.py "$d/playback" "$PWD/Resources/voice-setup/call_voice_worker.py"
