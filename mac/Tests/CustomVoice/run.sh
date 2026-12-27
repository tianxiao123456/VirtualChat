#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/virtualchat-voice-smoke.XXXXXX")"
trap '/bin/rm -rf "$TMP"' EXIT
APP="$TMP/Smoke.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/custom-voice"
cp "$ROOT/Resources/custom-voice/synthesize.py" "$APP/Contents/Resources/custom-voice/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.virtualchat.app.custom-voice-smoke</string>
<key>CFBundleExecutable</key><string>Smoke</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -O -parse-as-library "$ROOT/Sources/CustomVoice.swift" "$ROOT/Sources/VoiceEngine.swift" "$ROOT/Tests/CustomVoice/Smoke.swift" -o "$APP/Contents/MacOS/Smoke"
"$APP/Contents/MacOS/Smoke" "$@"
