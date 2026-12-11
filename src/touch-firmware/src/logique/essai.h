// SPDX-License-Identifier: GPL-3.0-or-later
// Automatic return to the bootloader for TRIAL images.
//
// A trial image counts the time since it started. If the host has not confirmed it (51 FB 10) before the end of the
// delay, it puts the touch panel back on its IAP bootloader by itself: the original firmware can then be written
// again over USB, even if the trial image's USB does not work. A confirmation only lasts until the next boot.
//
// Pure logic: the hardware timer (materiel/minuterie.c) calls essai_tic() at regular intervals.
#pragma once
#include <stdint.h>

void essai_demarrer(uint32_t tics_max);   // 0: no trial (final image)
void essai_valider(void);
int  essai_tic(void);                     // 1 if it is time to go back to the bootloader now
int  essai_en_cours(void);                // trial started, neither confirmed nor expired

// Counter of unconfirmed boots, kept in EEPROM in a single "thermometer" byte: 0xFF = 0 boots,
// 0x7F = 1, 0x3F = 2… Each boot clears one more bit, which can be written without erasing. An unexpected
// value counts as the maximum: when in doubt, the touch panel hands over to the bootloader (harmless).
int     essai_demarrages(uint8_t v);
uint8_t essai_compteur_plus_un(uint8_t v);
