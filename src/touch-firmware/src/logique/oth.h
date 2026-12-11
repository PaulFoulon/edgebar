// SPDX-License-Identifier: GPL-3.0-or-later
// Driver for the Edge's touch controller. The "oth_" prefix is the name this firmware uses for the touch
// controller protocol. Written from a DESCRIPTION of the protocol, without reusing any code.
//
// "BOE_YT7875" controller (7-bit address 0x2C, type 19 in the original firmware's numbering), as measured on the Edge:
//   start: bus scan (0x02 to 0x7F, first address that acknowledges), then a direct read of 30 bytes,
//          without any command; fixed range 2559 × 11504 (Y given × 16: 719 × 16);
//   frame: direct read of 75 bytes; byte 4 = number of contacts (frame ignored above 10);
//          10 contacts of 7 bytes from byte 5: c0 bits 7–6 = 00 if down, bits 3–0 = number;
//          X = c1 | (c2 & 0x0F) << 8; Y = (c2 & 0xF0) | c3 << 8; c4–c6 unused.
//
// The other controllers handled by the original firmware (at I²C addresses 0x10, 0x40 and 0x09) are not
// supported: the firmware reports it (diagnostics) and keeps USB running.
#pragma once
#include <stdint.h>
#include "hid.h"

#define OTH_ADRESSE_YT7875  0x2C
#define OTH_TYPE_YT7875     19
#define OTH_YT7875_MAX_X    2559
#define OTH_YT7875_MAX_Y    11504
#define OTH_TAILLE_TRAME    75

typedef struct {
    int  (*sonder)(uint8_t adr7);                              // 0 if the address answers (ACK)
    int  (*ecrire)(uint8_t adr7, const uint8_t *d, int n);     // 0 if everything is acknowledged
    int  (*lire)(uint8_t adr7, uint8_t *d, int n);             // 0 if the address answered
    void (*attendre_ms)(uint32_t ms);
} oth_bus;

enum {
    OTH_OK = 0,
    OTH_ERR_AUCUN = -1,        // no address answers
    OTH_ERR_ADRESSE = -2,      // an address other than 0x2C answers: controller not supported
    OTH_ERR_BUS = -6,          // I²C error during a frame
};

// Step reached by oth_init (diagnostic report): on failure, the one where it stopped.
enum {
    OTH_ETAPE_AUCUNE = 0,
    OTH_ETAPE_BALAYAGE = 1,
    OTH_ETAPE_IDENTITE = 2,    // read of the first 30 bytes
    OTH_ETAPE_PRET = 6,
};

typedef struct {
    uint8_t  adresse;          // 7 bits
    int8_t   type;             // 19; -1 unknown
    uint16_t max_x, max_y;     // raw range
    // Diagnostic report (logique/diag.h): filled by oth_init and oth_trame, never read by the driver.
    uint8_t  etape;            // OTH_ETAPE_*
    uint8_t  identite[6];      // start of the 30 bytes read at startup
    uint8_t  id_sans_reponse;
    uint8_t  trame[5];         // last frame read: bytes 4 to 8 (number of contacts, then the 1st contact)
} oth_etat;

int oth_init(oth_etat *e, const oth_bus *b);
// Full bus scan, from 0x02 to 0x7F, without stopping at the first answer (diagnostics only).
// Sets bit a%8 of carte[a/8] for each address that acknowledges; returns how many there are.
int oth_balayer(const oth_bus *b, uint8_t carte[16]);
// Returns the number of contacts written to bruts[] (10, RAW coordinates), 0 if the frame is ignored, or an
// error (< 0).
int oth_trame(oth_etat *e, const oth_bus *b, fl_contact bruts[10]);

// Pure function (tested on the Mac): 10 contacts of 7 bytes from p[0]; only the first nb_annonces can
// be down. Returns 10.
int oth_decoder_7(const uint8_t *p, int nb_annonces, fl_contact *c);
