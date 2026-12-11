// SPDX-License-Identifier: GPL-3.0-or-later
// Timer 0: one tick every 0.5 s (at 60 MHz), by interrupt, independent of the main loop.
// Used as a clock (scan time of multi-touch reports, diagnostic measurements) in every image, and for the automatic
// return to the bootloader in trial images ONLY: in the others, the interrupt handler contains no call to the
// bootloader (checked by build.sh).
#pragma once
#include <stdint.h>

#define MINUTERIE_TICS_PAR_SECONDE 2

void minuterie_demarrer(void);
// Time elapsed since minuterie_demarrer, in µs (ticks × 0.5 s + timer counter at 60 MHz); 0 if the timer has not
// been started (final images). Used for the measurements of the diagnostic report.
uint32_t minuterie_us(void);     // short durations (overflows after 71.6 min)
uint32_t minuterie_100us(void);  // in 100 µs: HID scan time, time since start-up (4.97 days)
