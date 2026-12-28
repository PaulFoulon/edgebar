#!/bin/bash
# Tests of the Firmware page's decisions (CatalogueFirmware.swift): versions offered for each chip, messages, recognized files.
# No screen, nothing sent anywhere, the user's copies are not touched.
# Usage: src/EdgeBar/Tests/PageFirmware/run.sh [--programme <Corsair's updater 1.0.0.14 (.exe)>] [--copie <display chip copy (.bin)>]
set -e
ici="$(cd "$(dirname "$0")" && pwd)"
src="$ici/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O "$src/CatalogueFirmware.swift" "$src/FirmwareLibre.swift" "$src/ProgrammeCorsair.swift" "$src/MajCorsair.swift" "$src/TouchFlasher.swift" \
    "$src/SauvegardeFirmware.swift" "$src/BootLogo.swift" "$src/LogoAncien.swift" "$src/BaseLocale.swift" "$src/SecoursLogo.swift" \
    "$src/VoieEcriture.swift" "$ici/main.swift" -o "$tmp/tests"
"$tmp/tests" "$tmp" "$src/../Resources/touch-firmware-v0.4.bin" "$@"
