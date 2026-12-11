#!/bin/bash
# Builds and runs the offline tests of the firmware with the Mac's compiler, with the address and undefined
# behavior sanitizers. No access to the screen or to the touch panel.
set -e
cd "$(dirname "$0")/.."
mkdir -p build
clang -std=c11 -Wall -Wextra -Werror -Wconversion -Wno-sign-conversion -fsanitize=address,undefined -g \
    tests/tests.c src/logique/secours.c src/logique/diag.c src/logique/hid.c src/logique/oth.c src/logique/usb_ctrl.c src/logique/essai.c \
    -o build/tests
./build/tests

# EEPROM driver and switch to the bootloader, against a simulated flash controller
clang -std=c11 -Wall -Wextra -Werror -Wconversion -Wno-sign-conversion -fsanitize=address,undefined -g -DFL_TEST_HOTE \
    tests/tests_eeprom.c src/materiel/eeprom.c src/materiel/iap.c src/materiel/garde.c src/logique/essai.c -o build/tests_eeprom
./build/tests_eeprom

# USB driver, against a simulated CH57x USB controller (full enumeration, rescue path, HID reports)
clang -std=c11 -Wall -Wextra -Werror -Wno-unknown-attributes -fsanitize=address,undefined -g -DFL_TEST_HOTE \
    tests/tests_usb.c src/logique/usb_ctrl.c src/logique/hid.c src/logique/secours.c -o build/tests_usb
./build/tests_usb

# Software I²C + touch controller driver, against pins and a touch controller simulated bit by bit
clang -std=c11 -Wall -Wextra -Werror -Wno-unknown-attributes -fsanitize=address,undefined -g -DFL_TEST_HOTE \
    tests/tests_i2c.c src/logique/oth.c -o build/tests_i2c
./build/tests_i2c

# Hardware layer and main.c: syntax and type check only (the Mac has no RISC-V target; the real build for the
# chip is done by build.sh).
clang -std=c11 -fsyntax-only -Wall -Wextra -Werror -Wno-unknown-attributes -Wno-pointer-to-int-cast \
    src/main.c src/materiel/systeme.c src/materiel/i2c_logiciel.c src/materiel/usb_ch57x.c \
    src/materiel/iap.c src/materiel/eeprom.c src/materiel/minuterie.c src/materiel/garde.c src/materiel/libc_min.c src/sonde.c
clang -std=c11 -fsyntax-only -Wall -Wextra -Werror -Wno-unknown-attributes -DFL_ESSAI_SECONDES=30 -DFL_SANS_TACTILE src/main.c
echo "hardware layer: syntax and types OK (not built for the chip here)"
