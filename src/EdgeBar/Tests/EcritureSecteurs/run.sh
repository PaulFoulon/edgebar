#!/bin/bash
# Simulation tests of the sector write (EcritureSecteurs.swift): the real engine against a simulated display chip.
# No screen, nothing sent anywhere. Usage: src/EdgeBar/Tests/EcritureSecteurs/run.sh [--images <folder of real images>]
set -e
ici="$(cd "$(dirname "$0")" && pwd)"
src="$ici/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O "$src/EcritureSecteurs.swift" "$ici/../PuceSimulee.swift" "$ici/main.swift" -o "$tmp/tests"
"$tmp/tests" "$@"
