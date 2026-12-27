# VirtualChat (macOS)

VirtualChat is a native SwiftUI desktop client for configurable AI conversations, optional local text-to-speech, voice calls, and a separate work mode. This is the **2.6.11 public source edition**, with a generic original companion persona and no third-party character imagery, private recording, voice model, API credential, personal conversation, or user memory.

## Build

- macOS 14 or newer with Xcode Command Line Tools / Xcode; some modern native speech features depend on newer macOS.
- From this directory, run `zsh build-mac.sh`. The script builds ARM64 and x86_64 and produces an ad-hoc-signed `build/VirtualChat.app`, including the restricted workspace file helper.
- Open the built app. This is an ad-hoc local build, not notarized; review the source and build locally rather than bypassing system protections for unknown downloads.
- Configure a compatible API provider, endpoint, model and your own API key in Settings. Multiple API connections and model-specific reasoning preferences are supported. No service credential is distributed.
- Public builds use a fresh generic bundle identifier and local data namespace; they do not migrate data from private builds.

## Capabilities and limitations

- Seven interface languages, customization of background appearance and assistant persona, local conversation/memory, multiple API profiles, context length preview, local speech input.
- Text chat works without any voicebank. Speech synthesis requires an independently installed, authorized GPT-SoVITS runtime and compatible user-supplied model/reference files; see `Resources/voice-setup/README.md` and `Resources/custom-voice/README.md`. **No voicebank or private installer package is included.**
- Workspace features provide restricted file operations, optional sandbox execution, a local editor, and a separately isolated browser. Review and authorize access to a workspace or tools. macOS accessibility/microphone/speech permissions are controlled by the user.
- Optional standalone browser installation: `bash Tests/WorkChrome/install-lightweight-runtime.sh`. This downloads a pinned official Chrome for Testing headless shell only when you explicitly run it. See `Tests/WorkChrome/RUNTIME.md`; check upstream updates before distribution.
- Monaco Editor is distributed under its included MIT license and third-party notices in `Resources/MonacoOffline/`. Other optional runtimes (Chrome, Blender, GPT-SoVITS, etc.) are not distributed here and are governed by their upstream licenses. The app does not represent or reproduce any real VTuber or character.

## Recent updates (2.6.0–2.6.11)

- Streaming voice calls with barge-in, cooperative cancellation, independent playback, typed input, persistent call state, floating control, separate call volume, and optional Computer Use with permission checks.
- Local recognition source includes Mandarin/bilingual streaming ASR, digit formatting, low-resource VAD, adaptive endpointing, route recovery, RNNoise input enhancement and optional second-pass recognition.
- Google Gemini TTS and Cloud TTS are independently selectable for chat, text-to-speech and calls; calls retry/fall back according to the configured route. API credentials remain local. Provider use may incur charges.
- Public source includes the signed RNNoise DSP helper, licensed telephone sound effects (no music), and English preprocessing data with upstream notices. Private voice weights, reference recordings, artwork, installer manifests and personal QA recordings/logs remain excluded.
- Native ASR model/runtime binaries are intentionally not distributed in this source checkout; the app can use device recognition when available, and has text input. To enable native ASR, supply the complete compatible signed `Resources/local-asr/runtime` bundle before building (see the pinned upstream versions, compilation instructions and model licenses in `Resources/local-asr/README.md`, `REFINEMENT.md` and `upstream-notices/`). Do not create an incomplete runtime directory; the build checks all required assets. Optional integration tests requiring those assets or a separately installed authorized voice runtime need that setup.
- The private full-runtime 2.6.11 validation used synthetic PCM, local TTS, simulated API and muted playback: 182 seconds, 12/12 correct turns; 92 functional groups and 33 compilation checks passed. End-to-playback median ~1.08s, not the 0.5s target; no live microphone or public API benchmark. The public variant has its own build verification.

## Earlier updates (2.3–2.5.1)

- Message-specific replies, read receipts, compact hover actions and message-specific voice replay, WAV export and speed controls.
- Separate Extensions (MCP plugins and local skill descriptions), permission controls, read-only Git review and adjacent workspace file previews.
- Voice search for compatible GPT-SoVITS and RVC models, verified public source links and user-confirmed import. Custom voices require authorized compatible weights; RVC uses system speech as its base.
- Faster local speech: persistent and prewarmed workers, CPU-thread tuning, native system speech for RVC and short-clause prefetch for voice calls. Latency depends on hardware, model and warm-up; network and recognition time are separate.
- Native Apple-style appearance by default, optional custom accent palette with light/dark adaptation, background color matching and one-click restoration.
- Additional mock and local regression tests for these features.

## Validation

Local-only synthetic tests are under `Tests/`; examples:

```sh
bash Tests/ModelEfforts/run.sh
bash Tests/APICredentialFiles/run.sh
bash Tests/ContextPreview/run.sh
bash Tests/WorkFiles/run.sh
```

Some optional integration tests require independently installed local voice/browser runtimes, permission grants or a mock local API; these tests do not imply those dependencies are included. Keep all private models, recording data, credentials, runtime artifacts and personal content out of version control.

## License and data

No open-source license is implied for the app itself by publication of source; the copyright holder may choose a license separately. Third-party license notices remain intact. API credentials are stored in user-private local files rather than the repository, and are not bundled. Only configure providers and tools you trust. Review the code and applicable dependencies before enabling any external service.
