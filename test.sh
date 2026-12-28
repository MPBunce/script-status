#!/bin/sh
# Checks scheduling, parsing and command running.
set -eu
cd "$(dirname "$0")"
out=$(mktemp -d)
swiftc Sources/Core.swift Sources/Storage.swift Sources/Schedules.swift Sources/GitSync.swift Sources/ScriptList.swift Tests/main.swift -o "$out/tests"
"$out/tests"
rm -rf "$out"
