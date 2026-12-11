#!/bin/bash
# Builds the open-source firmware for the CH57x chip of the XENEON EDGE touch panel. Writes NOTHING to the panel.
#
# Requirement: a RISC-V compiler (brew install riscv64-elf-gcc). No WCH library and no Corsair file: all the code
# of the image is in this folder.
#
#   build.sh [target] [--check]
#     probe      writes the bootloader marker and restarts, nothing else (proves the rescue path on a new chip)
#     usb-trial  clock + USB + rescue, no touch; goes back to the bootloader by itself after 30 s unless confirmed
#     trial      full firmware; goes back to the bootloader by itself after 30 s unless confirmed
#     final      full firmware, no automatic return (default): the image EdgeBar installs
#   --check: tests and image checks only, no .bin image
set -e
cd "$(dirname "$0")"

CC=${CC:-riscv64-elf-gcc}
OBJCOPY=${OBJCOPY:-riscv64-elf-objcopy}
OBJDUMP=${OBJDUMP:-riscv64-elf-objdump}
NM=${NM:-riscv64-elf-nm}
SIZE=${SIZE:-riscv64-elf-size}
TARGET=final; CHECK_ONLY=0
for a in "$@"; do
    case "$a" in
        --check) CHECK_ONLY=1 ;;
        probe|usb-trial|trial|final) TARGET=$a ;;
        *) echo "Usage: build.sh [probe|usb-trial|trial|final] [--check]"; exit 2 ;;
    esac
done

if ! command -v "$CC" >/dev/null; then
    echo "STOP: RISC-V compiler \"$CC\" not found (Homebrew: brew install riscv64-elf-gcc)."
    exit 1
fi

COMMON="src/materiel/systeme.c src/materiel/iap.c src/materiel/eeprom.c src/materiel/libc_min.c"
FULL="src/main.c src/logique/secours.c src/logique/diag.c src/logique/hid.c src/logique/oth.c src/logique/usb_ctrl.c \
      src/logique/essai.c src/materiel/i2c_logiciel.c src/materiel/usb_ch57x.c src/materiel/minuterie.c \
      src/materiel/garde.c"
EXTRA=()
case $TARGET in
    probe)     SRC="src/sonde.c $COMMON" ;;
    usb-trial) SRC="$FULL $COMMON"; EXTRA=(-DFL_ESSAI_SECONDES=30 -DFL_SANS_TACTILE '-DFL_VARIANTE="-usb"') ;;
    trial)     SRC="$FULL $COMMON"; EXTRA=(-DFL_ESSAI_SECONDES=30 '-DFL_VARIANTE="-essai"') ;;
    final)     SRC="$FULL $COMMON" ;;
esac

echo "== Tests of the logic and drivers (on the Mac)"
tests/run.sh

echo "== Building for the chip: $TARGET"
FLAGS=(-march=rv32imac_zicsr_zifencei -mabi=ilp32 -mcmodel=medany -Os -g -std=c11 -ffreestanding -fno-common
       -ffunction-sections -fdata-sections -Wall -Wextra -Werror "${EXTRA[@]}")
D=build/chip-$TARGET
rm -rf "$D" && mkdir -p "$D"
OBJ=""
for f in $SRC; do
    o="$D/$(basename "${f%.c}").o"
    $CC "${FLAGS[@]}" -c "$f" -o "$o"
    OBJ="$OBJ $o"
done
$CC -march=rv32imac_zicsr_zifencei -mabi=ilp32 -c src/materiel/demarrage.S -o "$D/demarrage.o"
ELF=$D/firmware.elf
$CC -march=rv32imac_zicsr_zifencei -mabi=ilp32 -nostartfiles -nostdlib -T lien.ld -Wl,--gc-sections \
    -Wl,-Map=$D/firmware.map "$D/demarrage.o" $OBJ -lgcc -o "$ELF"

echo "== Image checks"
symbol() { $NM "$ELF" | awk -v s="$1" '$3==s{print $1}'; }
calls() { $OBJDUMP -d --disassemble="$1" "$ELF" | grep -qE "<$2>"; }
$OBJDUMP -d -j .entree "$ELF" | grep -E '^ +1000:' | grep -q '<_demarrage>' \
    || { echo "STOP: 0x1000 does not jump to _demarrage"; exit 1; }
echo "0x1000: jump to _demarrage"
[ "$(symbol _vecteurs)" = "20003800" ] || { echo "STOP: interrupt table at the wrong address"; exit 1; }
for e in "16 interruption_tmr0" "17 interruption_gpio_a" "22 interruption_usb"; do
    set -- $e
    a=$(printf '%x' $((0x20003800 + 4 * $1)))
    $OBJDUMP -d --start-address=0x$a --stop-address=$(printf '0x%x' $((0x$a + 4))) "$ELF" | grep -q "<$2>" \
        || { echo "STOP: table entry $1 does not lead to $2"; exit 1; }
    case "$(symbol "$2")" in 2000*) ;; *) echo "STOP: $2 is not in RAM"; exit 1 ;; esac
    echo "table, entry $1: $2 (in RAM)"
done
# While the flash is being accessed, the chip cannot fetch instructions from flash: the EEPROM driver must be
# entirely in RAM and must never call code located in flash.
for s in eeprom_effacer_256 eeprom_ecrire; do
    adr=$(symbol $s)
    case "$adr" in 2000*) ;; *) echo "STOP: $s is not in RAM (0x$adr)"; exit 1 ;; esac
    for c in $($OBJDUMP -d --disassemble=$s "$ELF" | grep -E '\sjal\s' | grep -oE '\s[0-9a-f]+ <' | grep -oE '[0-9a-f]+'); do
        case "$c" in 2000*) ;; *) echo "STOP: $s calls 0x$c, in flash"; exit 1 ;; esac
    done
    if $OBJDUMP -d --disassemble=$s "$ELF" | grep -qE '\sjalr\s'; then echo "STOP: $s makes an indirect call"; exit 1; fi
    echo "$s: in RAM, no call to flash"
done
# Started by the bootloader, main may run in user mode, where any CSR instruction raises an exception. Only the
# start-up code and the interrupt handlers (always in machine mode) may use CSRs.
csr_outside=$($OBJDUMP -d "$ELF" | awk '/^[0-9a-f]+ <[^>]+>:$/ { f=$2; next } /\tcsr[rwsc]/ { if (f !~ /^<(_demarrage|interruption_[a-z0-9_]*)>:$/) print f, $0 }')
[ -z "$csr_outside" ] || { echo "$csr_outside"; echo "STOP: CSR instruction outside the start-up code and the interrupt handlers"; exit 1; }
echo "no CSR instruction outside the start-up code and the interrupt handlers"
startup=$($OBJDUMP -d --disassemble=_demarrage "$ELF")
l_mtvec=$(echo "$startup" | grep -n 'csrw.*mtvec' | head -1 | cut -d: -f1)
l_mstatus=$(echo "$startup" | grep -n 'csrs.*mstatus' | tail -1 | cut -d: -f1)
{ [ -n "$l_mtvec" ] && [ -n "$l_mstatus" ] && [ "$l_mtvec" -lt "$l_mstatus" ]; } || { echo "STOP: mtvec must be written before interrupts are enabled"; exit 1; }
# 0x1880 is loaded in two instructions (lui 0x2; addi -1920) just before the "csrs mstatus" that applies it
echo "$startup" | grep -B2 'csrs.*mstatus' | tr '\n' ' ' | grep -qE 'lui\s+t0,0x2 .*addi\s+t0,t0,-1920 .*csrs\s+mstatus,t0' \
    || { echo "STOP: the start-up code does not set MPP = machine (0x1880)"; exit 1; }
echo "$startup" | sed -n '/<_demarrage>:/,$p' | sed -n '2p' | grep -qE 'csrci?\s+mstatus,8' \
    || { echo "STOP: the first start-up instruction does not clear MIE"; exit 1; }
echo "$startup" | sed -n '/<_demarrage>:/,$p' | sed -n '2,8p' | grep -qE 'sw\s+t1,0\(t0\)' \
    || { echo "STOP: the start-up code does not disable the PFIC interrupts first"; exit 1; }
echo "start-up: MIE cleared by the 1st instruction, then the PFIC; mtvec before mstatus; main in machine mode (MPP = 0x1800)"
# Software reset in RAM, with no call to flash
adr=$(symbol remise_a_zero)
case "$adr" in 2000*) ;; *) echo "STOP: remise_a_zero is not in RAM"; exit 1 ;; esac
for c in $($OBJDUMP -d --disassemble=remise_a_zero "$ELF" | grep -E '\sjalr?\s' | grep -oE '\s[0-9a-f]+ <' | grep -oE '[0-9a-f]+'); do
    case "$c" in 2000*) ;; *) echo "STOP: remise_a_zero calls 0x$c, in flash"; exit 1 ;; esac
done
calls remise_a_zero eeprom_repos || { echo "STOP: remise_a_zero does not put the flash controller back to idle"; exit 1; }
echo "remise_a_zero: in RAM, flash controller back to idle first, no call to flash"
# Once the marker is written and verified, no other EEPROM operation
last=$($OBJDUMP -d --disassemble=iap_entrer "$ELF" | grep -oE '<eeprom_[a-z0-9_]+>' | tail -1)
[ "$last" = "<eeprom_ecrire>" ] || { echo "STOP: iap_entrer touches the EEPROM after writing the marker ($last)"; exit 1; }
echo "iap_entrer: writing the marker is the last EEPROM operation"

# Global, transitive check: no code placed in RAM (.highcode) calls or jumps to flash, except the three interrupt
# handlers (they call the USB logic, and none of them runs during a flash access: interrupts are off). Covers the
# EEPROM driver and everything it calls, remise_a_zero, attendre_us / attendre_ms and the I²C of the frames.
outside_ram=$($OBJDUMP -d -j .highcode "$ELF" | awk '
    /^[0-9a-f]+ <[^>]+>:$/ { f = $2; next }
    /\t(jal|jalr|j|tail|call)\t/ {
        if (match($0, /[0-9a-f]+ <[^>]+>/)) {
            target = substr($0, RSTART, RLENGTH); split(target, m, " ")
            if (m[1] !~ /^2000/ && f !~ /^<interruption_(usb|gpio_a|tmr0)>:$/) print f, target
        }
    }')
[ -z "$outside_ram" ] || { echo "STOP: code in RAM calls flash:"; echo "$outside_ram"; exit 1; }
echo "RAM: no call to flash outside the interrupt handlers"
# I²C of the frames in RAM, in the images that start touch; fails if the functions are gone or were renamed
if calls main demarrer_tactile || [ "$TARGET" = trial ] || [ "$TARGET" = final ]; then
    for f in lire_octet ecrire_octet; do
        adr=$($NM "$ELF" | awk -v s="$f" '$3==s || index($3, s".")==1 {print $1}' | head -1)
        case "$adr" in 2000*) ;; *) echo "STOP: $f missing or not in RAM ($adr)"; exit 1 ;; esac
    done
    echo "I²C: byte read and write in RAM"
fi

# Checks for each target
case $TARGET in
    probe)
        calls main iap_entrer || { echo "STOP: the probe does not call iap_entrer"; exit 1; }
        [ -z "$(symbol usb_demarrer)" ] && [ -z "$(symbol horloge_pll_60mhz)" ] \
            || { echo "STOP: the probe contains USB or the fast clock"; exit 1; }
        echo "probe: main → iap_entrer; no USB and no fast clock in the image" ;;
    usb-trial|trial)
        calls main minuterie_demarrer && calls main essai_demarrer \
            || { echo "STOP: the trial image does not start the automatic return"; exit 1; }
        calls interruption_tmr0 iap_entrer || { echo "STOP: the timer does not lead to the bootloader"; exit 1; }
        first_call=$($OBJDUMP -d --disassemble=main "$ELF" | grep -E '\sjalr?\s' | head -1 | grep -oE '<[^>]+>')
        [ "$first_call" = "<garde_demarrage>" ] || { echo "STOP: main does not call garde_demarrage first ($first_call)"; exit 1; }
        if [ $TARGET = usb-trial ]; then calls main demarrer_tactile && { echo "STOP: usb-trial starts touch"; exit 1; }; fi
        echo "$TARGET: garde_demarrage first in main; automatic return by the timer" ;;
    final)
        # The timer is the clock everywhere; only a trial image may use it to go back to the bootloader.
        if calls main essai_demarrer || calls main garde_demarrage || calls interruption_tmr0 iap_entrer \
           || calls interruption_tmr0 essai_tic; then
            echo "STOP: the final image arms the automatic return"; exit 1
        fi
        # Stronger: no symbol of the trial mechanism at all, and a single path to the bootloader
        if $NM "$ELF" | grep -qE ' (essai_tic|essai_demarrer|garde_demarrage|garde_valider)$'; then
            echo "STOP: the final image contains the trial mechanism"; exit 1
        fi
        callers=$($OBJDUMP -d "$ELF" | awk '/^[0-9a-f]+ <[^>]+>:$/ { f = $2; next } /<iap_entrer>/ && f != "<iap_entrer>:" { print f }' | sort -u | tr '\n' ' ')
        [ "$callers" = "<fl_question_secours>: " ] || { echo "STOP: iap_entrer called from somewhere else than the rescue path: $callers"; exit 1; }
        echo "final: no automatic return (the timer never calls the bootloader)" ;;
esac
$SIZE -A "$ELF" | grep -E '^\.(entree|highcode|text|data|bss) '

if [ $CHECK_ONLY -eq 1 ]; then
    echo "All checks passed (--check: no image produced)."
    exit 0
fi

IMG=build/touch-firmware_${TARGET}_0x1000.bin
$OBJCOPY -O binary "$ELF" "$IMG"
# Size a multiple of 4 (required by EdgeBar's TouchFlasher)
size=$(stat -f %z "$IMG")
while [ $((size % 4)) -ne 0 ]; do printf '\xff' >> "$IMG"; size=$((size + 1)); done
first=$(xxd -p -l 1 "$IMG")
[ $((0x$first & 0x7F)) -eq $((0x6F)) ] || { echo "STOP: the image does not start with a \"jal\" jump (byte $first)"; exit 1; }
[ "$size" -le $((0x3F000)) ] || { echo "STOP: image too large ($size bytes)"; exit 1; }

echo "== Image: $IMG ($size bytes)"
shasum -a 256 "$IMG"
echo
TESTED=../Resources/touch-firmware-v0.4.bin
if [ "$TARGET" = final ] && cmp -s "$IMG" "$TESTED"; then
    echo "Identical to the tested image bundled with EdgeBar (src/Resources/touch-firmware-v0.4.bin)."
elif [ "$TARGET" = final ]; then
    echo "DIFFERENT from the tested image bundled with EdgeBar: do not install it on an Edge before trying it"
    echo "with the trial images (probe, then usb-trial, then trial)."
else
    echo "Trial image ($TARGET): for testing a change only. It goes back to the bootloader by itself."
fi
