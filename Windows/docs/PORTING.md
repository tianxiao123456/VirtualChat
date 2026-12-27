# VirtualChat Windows port / 功能等价验收

**Baseline:** macOS 2.6.11 build 38, commit `d979fe089bc391ffc71e22dadf24bb0956550861`.
**Decision:** independent C# + WinUI 3 Windows application, with a portable .NET 10 core. Only the repository's `Windows/` subtree may be modified; the existing `mac/` subtree must remain byte-for-byte unchanged. This development branch is not a finished release.

## Architecture

- `VirtualChat.Core`: portable contracts, archive, memory, API transports, model selection, calls, cancellation and diagnostics. Preserve observable behavior and JSON formats. No device access, credentials or default telemetry. Pure tests run on macOS/Windows without network.
- `VirtualChat.Windows`: native WinUI 3 UI and Windows adapters. XAML pages follow macOS build 38 layout, hierarchy, theme, seven languages, interaction and Bézier timing; replace OS-specific menus/window chrome with native equivalents. Use Windows App SDK stable, x64 first; later ARM64 after acceptance. No Electron.
- Windows voice worker: WASAPI capture/render, explicit selected audio route, bounded buffers, channel-aware mono conversion, false-silence recovery, optional device AEC and controlled fallback. Sherpa-ONNX local bilingual recognizer, Silero VAD, RNNoise and optional refinement. Reuse authorized GPT-SoVITS/RVC weights and worker protocol; independent Python runtime with CPU default and optional CUDA, no weight modification. Web/Google TTS routes retain retry/fallback. No imported Mac executable or dylib.
- Windows agent broker: explicitly selected workspace, read-only/ask/auto within authorized scope; inspect reparse points, refuse escape paths, bounded reads/atomic writes, process cancellation. Actual process isolation uses restricted token/AppContainer and authenticated IPC; Windows Home does not include Windows Sandbox. Job Objects manage lifetime/resources, NOT a security boundary. Filesystem approvals cannot be silently bypassed. Browser isolated profile/WebView2, UI Automation over allowlisted apps. Clipboard, system permission dialogs, sensitive tools and external side effects retain confirmation.
- Installer: self-contained x64 binary or installer with separate authorized voice/runtime setup, resource verification, missing dependency diagnostics, upgrade and rollback; never distribute private models, portraits, API keys, chat data or logs. Local private data uses per-user AppData and Windows access controls. Export/import is opt-in, not automatic device-to-device disclosure.

## Feature matrix (all required)

Status definitions: `pending` = not implemented; `partial` = implementation started; `portable tested` = core fixture passed but Windows native verification still pending; `Windows verified` = actual Windows build and entry-point behavior verified. Only the last status counts for release.

| Area | Mac reference | Windows acceptance | Status |
|---|---|---|---|
| Shell and layout | App, StudioStyle, BackgroundSettings, CustomMark | sidebar, chat/voice/work/TTS/library/extensions/settings; native rounded controls, backgrounds, hover tooltips, responsive split views, Windows DPI | pending |
| Appearance and language | StudioTone, AppLanguage, AppearanceClock, StudioShortcuts | 7 languages, timed day/night, Apple-like default / custom tint, auto match, icon image, custom shortcuts | pending |
| First run | FirstRunGate, FirstRunOnboarding, VoiceSetup | dismissible one-time steps, voice install, API configuration, permissions, dot parallax and Bézier | pending |
| API connections | ChatAPI, APIExtras, APIConnectionPanel, APICredentialFiles, SavedAPIProfiles, ModelControl | endpoint/key scoped per profile, multiple providers/models, model-specific effort, no redirects/credential leaks | partial |
| Companion chatting | ConversationStore, Attachments, MessageInteraction, ContextPreview, LocalDraftCache | multiple conversations, read receipts, reply reference, regenerate, attachments/audio, context ring, hidden empty draft, search/export, message hover buttons | partial |
| Memory | UserMemory, UserMemorySettings, PersonalProfile, WorkPersona | seven-round local summary, long-term persona/profile, import/export, no memory injection into work, private work persona | partial |
| Voice and audio library | VoiceEngine, VoiceSetup, VoiceLibrary, CustomVoice, LongSpeech, MessageAudioMetadata, VoiceDiscovery | user-authorized local e4/custom GPT-SoVITS/RVC, Google TTS and system fallback, WAV naming/exports/search/import, separate volume | pending |
| Streaming local ASR | LocalASRSession, ModernCallSpeech, ASRRefinement, CallInputDSP, VoiceInput | Chinese/English/numbers, noise adaptation, second pass, route recovery, weak speech, local-only, no UI block | pending |
| Call state & API | VoiceCallCore, CallStreamingAPI, CallSpeechSegmenter, CallModelPolicy, CallLatency | warm-up, scoped Flash default/confirmed manual switch, duplex speech, typed input, supplement queue, natural clauses, failure handling, truthful stage timings | partial |
| Call UI & cues | VoiceCallView, CallAudioCues, CallCaptionMorph, CallFloatingBall | independent ring volume, logo transition, subtitle center/typewriter, floating ball, persistent minimized call, interrupt, mute, optional Computer Use | pending |
| Work harness | WorkMode, WorkProtocol, WorkFiles, WorkSandbox, WorkSandboxWire, WorkCommandRunner | permissions, persistent projects/drafts, explicit approval, bounded files, sandbox runner, cancellation, no access outside allowed scope | pending |
| Computer Use | WorkComputer, CallComputerTools | Windows UI Automation, file/app selection, per-tool approval, user controlled scopes | pending |
| Browser/editor/files | WorkChrome, WorkBrowserPanel, WorkEditorIntegration, WorkProjectExplorer, DefaultFileOpener | embedded isolated browser and local editor/preview side pane, Save As/Open With, file line links, Monaco | pending |
| Git/Blender | WorkGitSettings, WorkBlenderRunner | review/diff/commands in workspace, optional headless Blender, no silent push | pending |
| Plugins and skills | WorkMCPClient, WorkPluginCatalog, WorkPluginManager, WorkSkillManager | standalone page, GitHub/Gmail/Drive/Outlook and verified MCP endpoints, switch, per-tool grants, local skill import; untrusted tool output | pending |
| System resources | ResourceGovernor, IdleSleepPrevention, StudioNotifications | idle release, no orphan workers, per-mode notifications, keep awake only for active task | pending |
| Packaging | build-mac.sh equivalent | x64 WinUI build, first-run, offline voice/runtime setup, upgrade preserves data, unsigned development versus production sign clearly stated | pending |

## Release gate

1. Every Mac source mapped to a Windows implementation or explicitly equivalent Windows adapter. Refer to `macos-source-inventory.json`.
2. Port the 126 build-38 automated checks, including 33 compile checks where relevant; test each real UI entry point on Windows. Do not count a placeholder page or recreated screenshot as functionality.
3. Real three-minute continuous call on the RTX 3050 computer: ordinary turns, low-volume, pauses, multi-channel route switch, waiting supplements, interruption, typed input, disconnect/reconnect, no repeated/missing turns or incorrect TTS playback. Measure speech-end-to-output proxy separately from acoustic audibility and provider latency. Aim 90% ordinary turns within 2s, do not fabricate results or use filler speech.
4. User-facing parity check: seven languages, day/night/time-zone change, gestures/tooltips, all UI settings, extension toggles, work approvals, media imports/exports, browser and file views. Check idle RAM/threads, CPU and VRAM; compare warm and cold, CPU and CUDA. Never change sound quality parameters without explicit approval.
5. Independent Windows x64 build and install. Public commit only when authorized. No publishing anything from the Mac private runtime or user data.

Official implementation references: [Windows App SDK stable](https://learn.microsoft.com/windows/apps/windows-app-sdk/stable-channel), [WinUI deployment](https://learn.microsoft.com/windows/apps/package-and-deploy/unpackage-winui-app), [Windows UI Automation](https://learn.microsoft.com/windows/win32/winauto/uiauto-uiautomationoverview), [WASAPI](https://learn.microsoft.com/windows/win32/coreaudio/wasapi), [AppContainer](https://learn.microsoft.com/windows/win32/secauthz/appcontainer-isolation), [Sherpa ONNX C#](https://k2-fsa.github.io/sherpa/onnx/csharp-api/index.html).
