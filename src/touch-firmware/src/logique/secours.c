// SPDX-License-Identifier: GPL-3.0-or-later
#include "secours.h"
#include "../config.h"

secours_action secours_traiter(const uint8_t *req, int n, uint8_t rep[64], int *n_rep) {
    for (int i = 0; i < FL_TAILLE_SECOURS; i++) rep[i] = 0;
    rep[0] = FL_RAPPORT_SECOURS_IN;
    *n_rep = FL_TAILLE_SECOURS;

    // Like the original touch panel: byte 0 (report number) is not checked, only FB and the sub-command count.
    if (n < 3 || req[1] != 0xFB) { rep[1] = 0xB1; return SECOURS_RIEN; }

    switch (req[2]) {
    case 0x00:                      // ready?
        rep[1] = 0xA1; rep[2] = 0x01;
        return SECOURS_RIEN;
    case 0x01:                      // enter the bootloader
        rep[1] = 0xA1; rep[2] = 0x02;
        return SECOURS_ENTRER_IAP;
    case 0x02: {                    // version: 20 bytes of text from byte 1
        const char *v = FL_VERSION;
        for (int i = 0; i < 20 && v[i]; i++) rep[1 + i] = (uint8_t)v[i];
        return SECOURS_RIEN;
    }
    case 0x10:                      // confirm the trial (sub-command of the open-source firmware only; the original refuses it)
        rep[1] = 0xA1; rep[2] = 0x10;
        return SECOURS_VALIDER;
    case 0x11:                      // touch diagnostics (sub-command of the open-source firmware only; the original refuses it)
        rep[1] = 0xA1; rep[2] = 0x11;
        return SECOURS_DIAG;
    default:
        rep[1] = 0xB1;
        return SECOURS_RIEN;
    }
}
