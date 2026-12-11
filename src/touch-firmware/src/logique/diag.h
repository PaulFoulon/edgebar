// SPDX-License-Identifier: GPL-3.0-or-later
// Touch diagnostic report, returned over the rescue path (51 FB 11 → 50 A1 11 + report).
// Purpose: find out, without a development board or a probe, WHERE touch stops on the Edge:
// silent I²C bus, controller start refused at a precise step, or successful start but no frames.
//
// The report only READS the firmware's state: it acts neither on the bus, nor on the controller, nor on the flash.
// The original firmware refuses this sub-command (50 B1 00, no effect).
//
// The request 51 FB 11 p selects a page (byte 3, 0 by default). Byte 3 of the response is page × 16 + version.
//
// Page 0, version 3 (64 bytes; 16-bit integers are little-endian):
//    0  50   1  A1   2  11
//    3  0x03
//    4  touch ready (0/1)                5  last oth_init code (signed, OTH_*)
//    6  step reached by oth_init (OTH_ETAPE_*)
//    7  address used (7 bits)            8  sub-model (signed, -1 unknown)
//    9  X resolution (16 bits)          11  Y resolution (16 bits)
//   13  number of controller starts (16 bits)
//   15  first 6 of the 30 bytes read at controller start
//   21  start reads without a response (counter)
//   22  I²C bus unlocks (SDA found at 0 at controller start; 8 bits, saturating)
//   23  to 26: reserved, 0
//   27  pin levels at rest, before the controller reset
//   28  levels right after the reset     29  levels at the time of the request
//       (bit 0 SDA/PA12, bit 1 SCL/PA13, bit 2 RESET/PA14, bit 3 INT/PA15)
//   30  number of full bus scans (after a failed start)
//   31  map of the 7-bit addresses that acknowledge, 16 bytes (bit a%8 of byte a/8), last full scan
//   47  PA15 interrupts (16 bits)        49  frames read (16 bits)  51  frames with contacts (16 bits)
//   53  bus errors during a frame (16 bits)
//   55  USB reports sent (16 bits)       57  USB reports dropped (endpoint busy, 8 bits, saturating)
//   58  bit 7: USB configured by the host; bits 0–6: HID mode (0 mouse, 2 multi-touch)
//   59  last frame read, bytes 4 to 8: number of contacts, then the first 4 bytes of the 1st contact
//
// Page 1, version 1: timings, measured by timer 0 (which runs in every image). 32-bit integers.
//    3  0x11                              4  timer active (0/1)
//    5  time since the timer started, ms
//    9  actual duration of attendre_ms(10), µs (expected: 10,000)
//   13  duration of the last controller reset, µs (expected: 200,000)
//   17  duration of the last oth_init, µs 21  duration of the last full scan, µs
//   25  USB interrupts                   29  main loop iterations
//   33  loop iterations per µs in attendre_us (8 bits)
//   34  duration of the last frame read, µs
//   38  half-period of the I²C clock, µs (8 bits)
//
// Pure logic, no hardware access: tested on the Mac (tests/tests.c).
#pragma once
#include <stdint.h>

#define DIAG_VERSION        3
#define DIAG_VERSION_TEMPS  1

typedef struct {
    uint8_t  pret;
    int8_t   resultat, type;
    uint8_t  etape, adresse;
    uint16_t max_x, max_y, demarrages;
    uint8_t  identite[6];
    uint8_t  id_sans_reponse, deblocages;
    uint8_t  niveaux_repos, niveaux_apres_reset, niveaux_maintenant;
    uint8_t  balayages;
    uint8_t  carte[16];
    uint16_t interruptions, trames_lues, trames_avec_contacts, erreurs_bus, rapports_envoyes;
    uint8_t  rapports_abandonnes;
    uint8_t  usb_configure, mode_hid;
    uint8_t  trame[5];
} fl_diag;

typedef struct {
    uint8_t  active;
    uint32_t depuis_ms, attente_10ms_us, reset_us, init_us, balayage_us, interruptions_usb, tours_boucle;
    uint8_t  iter_par_us;
    uint32_t lecture_trame_us;
    uint8_t  i2c_demi_periode_us;
} fl_diag_temps;

// Write the report into rep[3..63] (rep[0..2] = 50 A1 11 are set by secours_traiter).
void diag_serialiser(const volatile fl_diag *d, uint8_t rep[64]);              // page 0
void diag_serialiser_temps(const volatile fl_diag_temps *t, uint8_t rep[64]);  // page 1

static inline uint8_t  diag_sature8(uint8_t v)   { return v == 0xFF ? v : (uint8_t)(v + 1); }
static inline uint16_t diag_sature16(uint16_t v) { return v == 0xFFFF ? v : (uint16_t)(v + 1); }
