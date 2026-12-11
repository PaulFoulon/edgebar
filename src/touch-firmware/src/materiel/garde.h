// SPDX-License-Identifier: GPL-3.0-or-later
// Guard for trial images: counts in the EEPROM the boots the host has not confirmed (51 FB 10).
// Beyond "max", the image hands control back to the bootloader as soon as it starts, before the clock, USB and touch.
// This protects it from a crash that would restart the chip in a loop before the timer delay runs out.
#pragma once

void garde_demarrage(int max);   // to call first thing in main
void garde_valider(void);        // resets the counter
