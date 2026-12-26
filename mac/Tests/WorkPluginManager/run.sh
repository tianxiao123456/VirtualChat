#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
python3 Tests/WorkMCP/mock.py "$d/port" "$d/trap" &
p=$!
trap 'kill "$p" 2>/dev/null || true; rm -rf "$d"' EXIT INT TERM
swiftc Sources/WorkMCPClient.swift Sources/WorkPluginManager.swift Tests/WorkPluginManager/Smoke.swift -o "$d/test"
for n in $(seq 1 80); do test -s "$d/port" && break; sleep .1; done
"$d/test" "http://127.0.0.1:$(cat "$d/port")" "$d/config"
test ! -e "$d/trap"
