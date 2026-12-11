// SPDX-License-Identifier: GPL-3.0-or-later
// Erasing and writing the CH57x EEPROM ("Data-Flash"), without any WCH library.
// Uses: set the marker that restarts the touch panel on its IAP bootloader (materiel/iap.c), and count the
// unconfirmed boots of trial images (materiel/garde.c).
#pragma once
#include <stdint.h>

// EEPROM map used by the open-source firmware:
//   0x000: bootloader marker (16 bytes), read and erased by the IAP bootloader
//   0x100: counter of unconfirmed boots of trial images (materiel/garde.c)
#define EEPROM_PAGE_MARQUEUR   0x000u
#define EEPROM_PAGE_COMPTEUR   0x100u

// Puts the flash controller back to idle (wake-up then close), as WCH does before a reset.
void eeprom_repos(void);

enum { EEPROM_OK = 0, EEPROM_ERR_DELAI = -1, EEPROM_ERR_VERIF = -2, EEPROM_ERR_ARG = -3 };

// Erases the 256-byte sector that holds "decalage" (offset in the EEPROM, a multiple of 256).
int eeprom_effacer_256(uint32_t decalage);
// Reads n bytes (1 to 256, without crossing a 256-byte boundary) through the controller.
int eeprom_lire(uint32_t decalage, uint8_t *d, int n);
// Writes n bytes (1 to 256, without crossing a 256-byte boundary) then reads them back to check. Without an erase
// first, a write can only turn bits from 1 to 0.
int eeprom_ecrire(uint32_t decalage, const uint8_t *d, int n);
