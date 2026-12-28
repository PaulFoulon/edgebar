#!/bin/bash
# Tests of the boot logo of display chip version 20250714V1 (LogoAncien.swift): format, checks, write to a simulated chip.
# No screen, nothing sent anywhere. Usage: src/EdgeBar/Tests/LogoAncien/run.sh [--image <image read from such a screen>]
set -e
ici="$(cd "$(dirname "$0")" && pwd)"
src="$ici/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O "$src/BootLogo.swift" "$src/LogoAncien.swift" "$src/LogoDessins.swift" "$src/BaseLocale.swift" "$src/SecoursLogo.swift" \
    "$src/EcritureSecteurs.swift" "$src/VoieEcriture.swift" "$ici/../PuceSimulee.swift" "$ici/main.swift" -o "$tmp/tests"
"$tmp/tests" "$@"
