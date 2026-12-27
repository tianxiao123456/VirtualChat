#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
javac --release 17 -d "$tmp" app/src/main/java/dev/virtualchat/android/DraftPolicy.java tests/DraftPolicySmoke.java
java -cp "$tmp" DraftPolicySmoke
