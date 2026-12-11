// SPDX-License-Identifier: GPL-3.0-or-later
// Entering the touch panel's IAP bootloader (0x0000–0x0FFF, never rewritten): this is the rescue path.
// On success, the touch panel restarts on its bootloader (4348:55E0) and the function does not return.
// It returns only if writing the marker failed (code < 0): the firmware then keeps running.
#pragma once

int iap_entrer(void);
