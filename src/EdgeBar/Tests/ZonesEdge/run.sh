#!/bin/bash
# Tests of the window zones geometry (ZonesGeometrie.swift): no screen, no window, nothing posted.
# Usage: src/EdgeBar/Tests/ZonesEdge/run.sh
set -e
ici="$(cd "$(dirname "$0")" && pwd)"
src="$ici/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O "$src/ZonesGeometrie.swift" "$ici/main.swift" -o "$tmp/tests"
"$tmp/tests" "$@"
