#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT INT TERM
mkdir "$d/repo"
cd "$d/repo"
git init -q -b main
printf 'before\n' > file.txt
git -c user.name=Fixture -c user.email=fixture@example.invalid add file.txt
git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
printf 'after\n' > file.txt
cd - >/dev/null
swiftc $(find Sources -name "*.swift" ! -name App.swift) Tests/WorkGitFiles/Smoke.swift -o "$d/test"
"$d/test" "$d/repo"
