#!/bin/bash
# Tests of the firmware copies kept at the user's request (SauvegardeFirmware.swift): saving, checking, preparing to put back.
# No screen, nothing sent anywhere, the user's folder is not touched.
# Usage: src/EdgeBar/Tests/SauvegardeFirmware/run.sh [--images <0501V_RC21 image> <20250714V1 image>] (512 KB, not included)
set -e
ici="$(cd "$(dirname "$0")" && pwd)"
src="$ici/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O "$src/SauvegardeFirmware.swift" "$src/BootLogo.swift" "$src/LogoAncien.swift" "$src/BaseLocale.swift" "$src/SecoursLogo.swift" \
    "$src/VoieEcriture.swift" "$ici/main.swift" -o "$tmp/tests"
"$tmp/tests" "$tmp/copies" "$@"
