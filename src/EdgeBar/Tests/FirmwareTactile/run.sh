#!/bin/bash
# Tests of Corsair's touch panel firmware taken from Corsair's updater (ProgrammeCorsair.lireTactile): made-up files.
# No screen, nothing sent anywhere. Usage: src/EdgeBar/Tests/FirmwareTactile/run.sh [--programme <Corsair's updater 1.0.0.14 (.exe)>]
set -e
ici="$(cd "$(dirname "$0")" && pwd)"
src="$ici/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O "$src/ProgrammeCorsair.swift" "$src/TouchFlasher.swift" "$ici/main.swift" -o "$tmp/tests"
"$tmp/tests" "$@"
