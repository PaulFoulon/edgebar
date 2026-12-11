// SPDX-License-Identifier: GPL-3.0-or-later
// Rescue path: vendor interface (HID page 0xFF0A), output report 0x51, response 0x50.
// Same protocol as the original touch panel, so that the existing tools (EdgeBar's TouchFlasher, command-line tools)
// can ALWAYS put the touch panel back on its IAP bootloader and rewrite it, whatever the state of touch.
//
//   51 FB 00  →  50 A1 01                "ready"
//   51 FB 01  →  50 A1 02, then entry into the bootloader (marker + restart, see materiel/iap.c)
//   51 FB 02  →  50 + 20 bytes of text   version
//   51 FB 10  →  50 A1 10                confirm the trial (trial images: stops the automatic return to the bootloader)
//   51 FB 11  →  50 A1 11 + report       touch diagnostics (logique/diag.h), read-only
//   other     →  50 B1 00                refused
//
// Pure logic, no hardware access: tested on the Mac (tests/tests.c).
#pragma once
#include <stdint.h>

typedef enum {
    SECOURS_RIEN = 0,
    SECOURS_ENTRER_IAP = 1,   // send the response, then enter the bootloader
    SECOURS_VALIDER = 2,      // the host confirms that the trial image works
    SECOURS_DIAG = 3,         // complete the response with the diagnostic report (diag_serialiser), then send it
} secours_action;

// req: report received (byte 0 = report number 0x51), n bytes.
// rep: response to send (64 bytes, byte 0 = 0x50); *n_rep receives its length.
secours_action secours_traiter(const uint8_t *req, int n, uint8_t rep[64], int *n_rep);
