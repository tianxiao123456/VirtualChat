# SenseVoiceSmall offline ASR refinement (isolated 2.6.9 experiment)

Only run this independently when the regular streaming result is suspected
unreliable. Do not prewarm or continually retain this model. The native
runtime itself has no microphone, network, audio disk I/O or user API.

## Assets and license
- `runtime/refine/model.int8.onnx` — SenseVoiceSmall by FunAudioLLM / FunASR,
  Alibaba Group; official Sherpa 2024-07-17 INT8 conversion pinned to
  `6a65851692da9706cbddfac66ea9b96ebb1dee21`.
  [Official model documentation](https://k2-fsa.github.io/sherpa/onnx/sense-voice/pretrained.html)
  and [pinned conversion](https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/tree/6a65851692da9706cbddfac66ea9b96ebb1dee21).
  Model SHA-256 verified against publisher; `manifest.json` retains each exact
  file's size/hash. Only model, tokens, full license and attribution included,
  not external recordings. Model/license is **FunASR Model Open Source License
  v1.1** plus [official SenseVoiceSmall redistribution/commercial clarification](https://github.com/QwenAudio/SenseVoice/blob/main/MODEL_LICENSE.md)
  as bundled in `SenseVoiceSmall-MODEL-LICENSE.md`; retain model and author
  name/source in app About/Licenses, forwarding the entire license. It is not
  the separate sherpa-onnx Apache-2.0 runtime license.
- `runtime/virtualchat-refine` — signed Universal2 helper (arm64 & x86_64).
  Source `refine_worker.c`, existing v1.12.20 C API. Reuse the signed
  `libsherpa-onnx-c-api.dylib`, `libonnxruntime.dylib` and
  `silero_vad.int8.onnx` already bundled at the same runtime directory.
  The three **symlinks in this test directory are only for local testing**;
  do not copy them into the application. Copy helper and entire refine/ asset
  directory into the existing app resource runtime, sign/verify helper with
  the rest of app. No other model or library changes required.
- No Apple Speech or third-party API use in this native experiment.

## Protocol
Launch only after a completed uncertain utterance:
```
virtualchat-refine /.../local-asr/runtime/refine/model.int8.onnx /.../local-asr/runtime/refine/tokens.txt auto
```
Last parameter may be `zh`, `en`, or `auto` (for mixed speech). Marker
`{"event":"boot","id":0,"text":"refine:auto"}`. Each input packet consists of
three 32-bit unsigned **little-endian** values (op, nonzero turn ID, sample
count), followed by that count of Float32 16kHz mono PCM values; maximum
8192 samples per packet, 320000 actual samples per turn (20 seconds).
Everything else is rejected; PCM remains in bounded memory, erased after
reset/final. No partial result. Raw text, built-in ITN off.

* 1 / ID / 0: begin, resets older data; ready event.
* 2 / ID / n: append PCM; ack text is cumulative **actual** sample count
  each ≥4096 increment. Tail may be less than 4096; don't wait forever
  for a final tail ACK; op3 drains all ordered input. Length over 20s emits
  error and discards the turn (no truncation).
* 3 / ID / 0: analyze buffered actual audio with Silero then offline recognition;
  emits one final JSON with `text`, `sampleCount`, `vadAvailable`,
  `voiceDetected`, `voicedSamples`, `longestVoicedSamples`, matching ID.
  VAD evidence counts actual samples using 512-frame predictions including
  hysteresis, not calibrated speech confidence. `voiceDetected=true` only
  if >4800 contiguous speech-marked samples. Missing VAD reports false/0.
* 8 / ID / 0: reset matching turn before inference, emits cancelled; no final.
  During synchronous op3 recognition, do not wait on op8 — kill only the
  owned subprocess and drop its generation's callbacks, then restart if
  later needed. Native watchdog: 12s boot/decode, 5s receive inactivity,
  30s idle exit (SIGALRM); Swift should enforce its shorter allowed latency
  and release immediately/short idle, preserving primary result on timeout.
* Use initial streaming text and the existing VAD/endpoint/permissions,
  not speculative output. **SenseVoice can emit text from pure silence**:
  if initial result is empty, require positive same-PCM speech evidence
  and a complete accepted user utterance before considering any second
  result. Do not send/refine from microphone noise. If initial text is
  meaningful, do not blindly replace it based on merely different text;
  extreme mixed noise can regress. No digits preserving context should be
  invented, and output should pass the existing deterministic text formatter.

## Reproducible testing
```
python3 benchmark.py
```
Primary comparison uses the existing 2.6.8 online runtime read-only. The
script generates synthetic local voices (Tingting, Samantha, Daniel, Karen)
inside a deleted temporary directory and seeded additive colored noise/hum,
with 10 utterances × 5 conditions (clean, -30.5dB weak, +5dB noise, -3dB
noise, weak +5dB noise). It compares CER in Chinese/mixed and WER in English,
and also checks silence/noise negative controls, exact counts, VAD, cancellation,
20s guard, empty reset, explicit English and owned-process termination.
See benchmark.log. This is a small synthetic noisy-speech experiment, not
a real microphone, accent, AEC, room noise, or end-to-end conversation test.

On local M2 Pro, cold model boot 0.79–0.91s, warm comparison medians ~349–364 ms,
max399–454 ms, 1 Mach thread (nice +3), peak resident memory 987–991 MiB
in these short trials, idle measured CPU 0.00s. Extra model disk ~229MiB.
Do not claim sub-half-second cold refinement. Only trigger on uncertainty
and fall back to primary on timeout/resource pressure. Existing full ASR
path remains untouched.
