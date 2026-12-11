// SPDX-License-Identifier: GPL-3.0-or-later
// The bootloader stays in update mode as long as it finds a 16-byte marker at the start of the chip's EEPROM
// (FB 01 FB 02 … FB 08), and erases it itself at the end ("83 00"). Marker, location and order of operations as
// observed in the original firmware: erase, write the 16 bytes, wait, restart. No privileged instruction (the program
// may run in user mode behind the bootloader), and nothing is erased after the marker. The original firmware erases
// 4 KB; here, 256 bytes are enough for the marker and touch less memory.
//
// The EEPROM is driven by our own code (materiel/eeprom.c): no WCH library is needed.
#include "iap.h"
#include "eeprom.h"
#include "systeme.h"
#include <stdint.h>

int iap_entrer(void) {
    uint8_t marqueur[16];
    for (int i = 0; i < 8; i++) { marqueur[2 * i] = 0xFB; marqueur[2 * i + 1] = (uint8_t)(i + 1); }
    // Interrupts disabled through the PFIC, without any privileged instruction: this code may run in user mode.
    irq_etat e = irq_tout_couper();
    // Trial image counter reset BEFORE the marker: once the marker is written and checked, no other EEPROM
    // operation. It does not matter if this erase fails.
    (void)eeprom_effacer_256(EEPROM_PAGE_COMPTEUR);
    int r = eeprom_effacer_256(EEPROM_PAGE_MARQUEUR);
    if (r == EEPROM_OK) r = eeprom_ecrire(EEPROM_PAGE_MARQUEUR, marqueur, 16);
    if (r != EEPROM_OK) { irq_tout_retablir(e); return r; }   // failure: stay on this firmware
    attendre_us(10000);
    remise_a_zero();
}
