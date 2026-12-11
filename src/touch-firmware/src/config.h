// SPDX-License-Identifier: GPL-3.0-or-later
// Open-source firmware for the XENEON EDGE touch panel — shared settings.
// Written from scratch. The hardware facts (pins, touch controller protocol) come from an analysis of the
// original hardware and firmware; no Corsair code is reused.
#pragma once

// USB identity: that of the original touch panel, so that EdgeBar and the rescue path (51 FB 01 → bootloader)
// recognize the panel without any change.
#define FL_VID          0x27C0u
#define FL_PID          0x0859u
#define FL_BCD_DEVICE   0x0100u

// Version returned by "51 FB 02" (20 bytes at most, padded with zeros). build.sh adds a suffix to the
// trial images ("-essai", "-usb") so that it is always clear which one is running.
#ifndef FL_VARIANTE
#define FL_VARIANTE     ""
#endif
#define FL_VERSION      "v0.4-libre" FL_VARIANTE

#define FL_MAX_DOIGTS   10

// HID ranges announced to the host (identical to the original firmware, which EdgeBar expects).
#define FL_HID_MAX_X    16383u
#define FL_HID_MAX_Y    9599u
// Size of the active area, in hundredths of a cm (14.5" 32:9 panel: about 354.5 × 99.7 mm).
#define FL_PHYS_X       3545u
#define FL_PHYS_Y       997u

// Port A pins (as used by the original firmware).
#define FL_BROCHE_SDA   (1u << 12)   // PA12
#define FL_BROCHE_SCL   (1u << 13)   // PA13
#define FL_BROCHE_INT   (1u << 15)   // PA15: "frame ready", signaled by the controller; held at 0 during the reset
// Half-period of the I²C clock, in µs: 2 µs gives about 200 kHz, a 75-byte frame in ≈ 3 ms (5 µs before:
// ≈ 7 ms). The original firmware goes faster still (a 3-"nop" pause), but it drives SDA to 1; here SDA
// is released onto the pull-up resistor, whose value is unknown: a margin is kept. Actual duration of a frame
// read: diagnostic report, page 1.
#ifndef FL_I2C_DEMI_PERIODE_US
#define FL_I2C_DEMI_PERIODE_US  2
#endif
#define FL_BROCHE_RST   (1u << 14)   // PA14: touch controller reset, active low

// HID reports (same numbers as the original touch panel: EdgeBar and its tools know them).
#define FL_RAPPORT_MULTIPOINT   13   // 10 fingers
#define FL_RAPPORT_SOURIS       7
#define FL_RAPPORT_MAX_DOIGTS   10   // feature: maximum number of fingers
#define FL_RAPPORT_MODE         33   // feature: "Device Mode" (0 mouse, 2 multi-touch)
#define FL_RAPPORT_SECOURS_IN   0x50
#define FL_RAPPORT_SECOURS_OUT  0x51

#define FL_TAILLE_MULTIPOINT    54   // 1 + 10 × 5 + 2 + 1
#define FL_TAILLE_SOURIS        7    // 1 + 1 + 2 + 2 + 1
#define FL_TAILLE_SECOURS       64   // report number + 63 bytes
