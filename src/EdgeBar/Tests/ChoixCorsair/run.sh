#!/bin/bash
# Tests of the choice of what to install from Corsair's updater (ChoixCorsair.swift): boxes, microcontroller alone, one chip after
# the other, interruptions. On a simulated Edge and a simulated touch panel, with made-up images.
# No screen, nothing sent anywhere. Usage: src/EdgeBar/Tests/ChoixCorsair/run.sh
set -e
ici="$(cd "$(dirname "$0")" && pwd)"
src="$ici/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O "$src/ChoixCorsair.swift" "$src/CatalogueFirmware.swift" "$src/FirmwareLibre.swift" "$src/ProgrammeCorsair.swift" "$src/MajCorsair.swift" \
    "$src/EdgeSimule.swift" "$src/ProtectionsMaj.swift" "$src/TouchFlasher.swift" "$src/SauvegardeFirmware.swift" "$src/BootLogo.swift" \
    "$src/LogoAncien.swift" "$src/BaseLocale.swift" "$src/SecoursLogo.swift" "$src/VoieEcriture.swift" "$ici/main.swift" -o "$tmp/tests"
"$tmp/tests" "$src/../Resources/touch-firmware-v0.4.bin"
