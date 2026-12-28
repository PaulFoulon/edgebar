#!/bin/bash
# Tests of the Corsair update: reading Corsair's updater (ProgrammeCorsair.swift) and the update engine (MajCorsair.swift)
# against a simulated Edge, directly and through the real link's logic (LiaisonUSB.swift) with made-up USB devices.
# No screen, nothing sent anywhere: the USB access (TransportIOKit.swift) is compiled, never created.
# Usage: src/EdgeBar/Tests/MajCorsair/run.sh [--programme <XENEON_EDGE_Firmware_Updater_V1.0.0.14.exe>]
set -e
ici="$(cd "$(dirname "$0")" && pwd)"
src="$ici/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O "$src/ProgrammeCorsair.swift" "$src/MajCorsair.swift" "$src/EdgeSimule.swift" "$src/LiaisonUSB.swift" \
    "$src/TransportIOKit.swift" "$src/ProtectionsMaj.swift" "$ici/FauxTransport.swift" "$ici/main.swift" -o "$tmp/tests"
"$tmp/tests" "$@"
