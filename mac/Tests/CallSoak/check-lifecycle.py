# Static/data-backed UX validation. Re-run against updated source to make sure
# retained-capture and echo gating invariants agree with observed timings.
import sys,pathlib
s=pathlib.Path(sys.argv[1])/'Sources'
c=(s/'VoiceCallCore.swift').read_text()
v=(s/'VoiceCallView.swift').read_text()
m=(s/'ModernCallSpeech.swift').read_text()
for n,yes in {
 'view_immediately_treats_started_as_connected':'private var connected:Bool {call.started != nil}' in v,
 'call_sets_connected_before_capture_ready':('started=Date()\n                if useCallCues' in c),
 'startup_cue_suppression_300ms':'try await Task.sleep(for:.milliseconds(300))' in c,
 'separate_connected_and_listen_ready':'listenReadyAt=ContinuousClock.now;self.phase = .listening' in c,
 'per_utterance_echo_rejection_reset':('func beginIndependentUtterance(){rejected=nil}' in m and 'barge?.beginIndependentUtterance()' in c),
 'post_playback_fresh_utterance_provenance': 'freshPostPlaybackUtterance' in c
}.items():print(n,yes)
