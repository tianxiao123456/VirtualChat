#!/bin/bash
# Official release pinned after local integration testing; this never alters ordinary Chrome.
set -euo pipefail
VERSION=159.0.8154.112
case "$(uname -m)" in
    arm64) PLATFORM=mac-arm64;;
    x86_64) PLATFORM=mac-x64;;
    *) echo "Unsupported CPU architecture"; exit 1;;
esac
BASE="$HOME/Library/Application Support/VirtualChatCompanion/ChromiumRuntime"
DEST="$BASE/$VERSION"
mkdir -p -m 700 "$BASE"
if [ -x "$DEST/chrome-headless-shell-$PLATFORM/chrome-headless-shell" ]; then
    echo "Pinned runtime already exists. No changes."; exit 0
fi
if [ -e "$DEST" ]; then
    echo "Existing runtime appears incomplete. Inspect and move it aside manually before reinstalling."; exit 1
fi
TMP=$(mktemp -d "$BASE/.install.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
URL="https://storage.googleapis.com/chrome-for-testing-public/$VERSION/$PLATFORM/chrome-headless-shell-$PLATFORM.zip"
curl --fail --show-error --silent --proto '=https' --tlsv1.2 --max-time 300 --dump-header "$TMP/headers" --output "$TMP/engine.zip" "$URL"
python3 - "$TMP" "$PLATFORM" <<'PY'
import pathlib,sys,base64,hashlib,re,zipfile
d=pathlib.Path(sys.argv[1])
headers=(d/'headers').read_text()
md5=re.search(r"(?mi)^x-goog-hash:[^\n]*\bmd5=([^\s,]+)", headers)
assert md5, "Official MD5 missing"
expected=md5.group(1)
if sys.argv[2]=='mac-arm64': assert expected=='EZ9/lhp01MrOrjhyE6yK0A=='
actual=base64.b64encode(hashlib.md5((d/'engine.zip').read_bytes()).digest()).decode()
assert actual==expected, "Download checksum mismatch"
with zipfile.ZipFile(d/'engine.zip') as z:
    assert all(not pathlib.PurePosixPath(i.filename).is_absolute() and ".." not in pathlib.PurePosixPath(i.filename).parts for i in z.infolist())
    assert z.testzip() is None
print('Verified download MD5:',expected)
PY
ditto -x -k "$TMP/engine.zip" "$TMP/unpacked"
BIN="$TMP/unpacked/chrome-headless-shell-$PLATFORM/chrome-headless-shell"
codesign --verify --strict "$BIN"
"$BIN" --version | grep -F "$VERSION"
shasum -a 256 "$BIN" | cut -d" " -f1 > "$(dirname "$BIN")/runtime-sha256.txt"
chmod 600 "$(dirname "$BIN")/runtime-sha256.txt"
mv "$TMP/unpacked" "$DEST"
echo "Installed verified independent Chromium runtime at $DEST"
