# Independent Chromium engine
The app prefers standalone Chrome for Testing headless shell (Chromium/Blink), version 159.0.8154.112. It is not bundled in the app and runs only when explicitly started. It is independent of your daily browser and uses a fresh private temporary profile, local-only debugging socket and normal browser sandbox. The current Mac has the engine installed; other Mac users may run:

```bash
bash Tests/WorkChrome/install-lightweight-runtime.sh
```

Download catalogue: https://googlechromelabs.github.io/chrome-for-testing/
Open-source Chromium headless code: https://chromium.googlesource.com/chromium/src/+/main/headless/
The mac-arm64 release archive is 105866992 bytes; Google Storage MD5 EZ9/lhp01MrOrjhyE6yK0A==; executable SHA256 c01383e99875e796823e462bc00809b55b04d0047abd57f0bfecd5364a7b58d1. The upstream executable is ad-hoc signed, not signed under a Google TeamIdentifier. HTTPS and matching official object checksum establish transfer integrity, not a separately published publisher signature. License is retained in the installed engine. This engine is pinned; review current stable and security updates, update the pin and checksums in the installer and selector and rerun tests before distributing new versions. x64 installation is offered by the official catalogue but has not been run on this arm64 machine.

If the runtime does not exist, the app clearly identifies the isolation-only Google Chrome fallback. No daily profile is accessed. If a standalone engine exists but cannot launch, the app reports failure rather than silently switching executable.
