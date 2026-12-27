# VirtualChat optional local capture enhancement (isolated stage)

**Integration:** copy Sources/CallInputDSP.swift and Resources/call-input-dsp/
into the target source/resources tree. Include Swift source in app build. It
loads only an absolute bundled path by default and verifies a strict code
signature and version before resolving the C ABI. Missing/invalid library or
state allocation failure falls back to the same raw values, zero latency.
Instantiate/use/reset/release on the existing serial conversion queue, not
the realtime audio callback or UI. No mic, speaker, external service, network,
system settings, or persisted recordings are accessed by this module.

API: processPair([Float]) -> (dry:[Float], enhanced:[Float]); both output
counts equal the input count, and both represent the same sample indices.
Use enhanced for VAD, dry for actual ASR token decoding/full verification.
The dry stream is delayed exactly 340 samples (21.25ms) and otherwise
unchanged for finite [-1,1] input. Two FIR low-pass resampling filters
(16→48→16kHz) have 20 samples combined group delay, RNNoise overlap-add
160, arbitrary chunk framing adds 160. Native scratch state bounded.
finishPair() adds exactly 340 final samples then resets; use only for finite
offline capture/explicit end if draining, not cancellation/mute/hangup,
where old samples must be discarded. Automatic end after natural silence
already includes >21.25ms tail silence. Normal voice input without
VAD can skip this module entirely to avoid manual-stop latency.

WebRTC APM modern implementation uses the WebRTC GN/Ninja dependency graph,
which is too heavy for this budget and not present on the machine. No
incomplete WebRTC or AEC implementation is claimed. Local RNNoise v0.1 has
embedded weights distributed with its BSD source, small fixed model and
no external dependencies. First-use common FFT initialization is
serialized; each stream has independent persistent state. Conservative
digital gain <=+6dB; only sustained high-confidence modulated speech eligible.
No AGC hardware control. This is not AEC: no synchronized far-end signal.
Retain existing playback echo text/energy protections.

Pinned source: https://codeload.github.com/xiph/rnnoise/tar.gz/refs/tags/v0.1
SHA-256: 488f6d6eb5f021f18e14fd194150b264bd1798b24f3ac8d54a778ab95aebff61
build_dsp.sh verifies source archive, builds arm64 + x86_64 Mach-O against
macOS14, ad-hoc signs and validates. The native source derives its embedded
model from upstream v0.1 source. Include RNNoise-LICENSE.txt and
RNNoise-AUTHORS.txt with distribution. Use signed dylib or rebuild from
pinned archive. No claim that x86_64 was executed; arm64 tested.

Tests/metrics.py generates deterministic synthetic noise for local synthetic
speech fixture. Tests/Smoke.swift verifies actual signed Swift load,
packet-size invariance, fallback, reset, drain and bit-exact dry alignment.
Tests/asr_matrix.py uses actual existing signed native Mandarin worker
without accessing mic/API. DSP enhances weak mixed noise VAD but can degrade
lexical ASR: do NOT substitute enhanced PCM for dry full decoding. See logs.
Generated test WAVs are speech-only local synthetic test fixtures and need
not ship. Only Native/call_input_dsp.c is shipping native source; optional
reference versions are A/B nonshipping artifacts.
