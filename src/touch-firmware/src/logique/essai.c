// SPDX-License-Identifier: GPL-3.0-or-later
#include "essai.h"

static volatile uint32_t restant;
static volatile uint8_t actif;

void essai_demarrer(uint32_t tics_max) { restant = tics_max; actif = tics_max != 0; }

void essai_valider(void) { actif = 0; }

int essai_tic(void) {
    if (!actif) return 0;
    if (restant > 0) restant--;
    if (restant == 0) return 1;   // stays "active": if the return to the bootloader fails, it is tried again at the next tick
    return 0;
}

int essai_en_cours(void) { return actif; }

int essai_demarrages(uint8_t v) {
    int n = 0;
    while (n < 8 && !(v & (0x80u >> n))) n++;          // bits at 0, starting from the top
    if ((uint8_t)(v << n) != (uint8_t)(0xFFu << n)) return 8;   // unexpected pattern: counted as the maximum
    return n;
}

uint8_t essai_compteur_plus_un(uint8_t v) { return (uint8_t)(v >> 1); }
