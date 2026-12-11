// SPDX-License-Identifier: GPL-3.0-or-later
// Driver for the CH57x USB controller (full-speed device). Everything goes through the USB interrupt:
// the rescue path (51 FB 01) stays reachable even if the main loop is stuck.
#pragma once
#include <stdint.h>

void usb_demarrer(void);
// Non-blocking send on an IN endpoint (1, 2 or 3). Returns 0 if the endpoint was busy (report dropped).
int  usb_envoyer(uint8_t ep, const uint8_t *d, int n);
int  usb_pret(void);   // configured by the host
extern volatile uint32_t usb_interruptions;   // number of USB interrupts (diagnostic report)
