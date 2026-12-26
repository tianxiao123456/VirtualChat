#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
D="$(mktemp -d /private/tmp/virtualchat-worktest.XXXXXX)"
trap 'rm -rf "$D"' EXIT
swiftc Sources/WorkFiles.swift Sources/WorkSandboxWire.swift Helpers/WorkSandboxMain.swift -o "$D/helper"
swiftc Sources/WorkSandboxWire.swift Sources/WorkSandbox.swift Tests/WorkSandbox/Smoke.swift -o "$D/smoke"
"$D/smoke" "$D"
clang Tests/WorkSandbox/probe.c -o "$D/probe"
echo synthetic > "$D/outside"
P=$(sed -n '/^    (version/,/^    (allow file-read\* file-write/p' Sources/WorkSandbox.swift)
/usr/bin/sandbox-exec -D "PROJECT=$D/project" -D "BACKUP=$D/backups" -D "HELPER=$D/probe" -p "$P" "$D/probe" "$D/outside"
