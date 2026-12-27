# VirtualChat Windows (WinUI 3)

This is the separate Windows rewrite of macOS 2.6.11 build 38. **Development in progress; not yet a feature-complete or verified Windows application.** The existing `mac/` source is not modified.

- Native Windows UI: C# / WinUI 3 / Windows App SDK, initially x64.
- Business core: .NET 10, portable tests. See [feature parity and acceptance](docs/PORTING.md) and the [remaining work checklist (中文)](docs/TODO.zh-CN.md).
- `src/VirtualChat.Core` contains the first portable ports; no access to the private Mac installation or API keys. `src/VirtualChat.Windows` will hold the Windows UI and OS-specific adapters.
- Run pure tests from this directory: `dotnet run --project tests/VirtualChat.Core.Smoke`. Windows UI build and real hardware tests require a Windows development environment.

No private voicebank, image, model, credential or chat data is included. Copy/export personal data only with the user's explicit choice. Do not distribute or claim complete parity from this branch until the release criteria are met.
