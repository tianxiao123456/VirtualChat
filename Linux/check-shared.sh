#!/bin/sh
# Compare source manifests and contents; build outputs are deliberately excluded.
set -eu
cd "$(dirname "$0")"
python3 - <<'PY'
from pathlib import Path
import sys
def paths(base):
    found={Path("Directory.Build.props"),Path("global.json")}
    for root in ("src/VirtualChat.Core","tests/VirtualChat.Core.Smoke"):
        for p in (base/root).rglob("*"):
            rel=p.relative_to(base)
            if not {"bin","obj"}.intersection(rel.parts) and p.is_file(): found.add(rel)
    return found
linux=Path("."); win=Path("../Windows")
if not win.is_dir(): sys.exit("Place Linux/ and Windows/ side by side to compare.")
a,b=paths(linux),paths(win)
drift=sorted((a^b)|{p for p in a&b if (linux/p).read_bytes()!=(win/p).read_bytes()})
if drift: sys.exit("Shared source drift:\n"+"\n".join(map(str,drift)))
print(f"PASS {len(a)} files identical to Windows portable source + tests + toolchain settings")
PY
