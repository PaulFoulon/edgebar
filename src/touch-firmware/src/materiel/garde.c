// SPDX-License-Identifier: GPL-3.0-or-later
#include "garde.h"
#include "eeprom.h"
#include "iap.h"
#include "systeme.h"
#include "../logique/essai.h"
#include <stdint.h>

void garde_demarrage(int max) {
    uint8_t v;
    irq_etat e = irq_tout_couper();   // through the PFIC, without any privileged instruction
    if (eeprom_lire(EEPROM_PAGE_COMPTEUR, &v, 1) == EEPROM_OK) {
        if (essai_demarrages(v) >= max) {
            iap_entrer();          // returns only on failure: the timer takes over
        } else {
            uint8_t n = essai_compteur_plus_un(v);
            (void)eeprom_ecrire(EEPROM_PAGE_COMPTEUR, &n, 1);   // one more bit to 0, without an erase
        }
    }
    // Read failed: carry on; the timer remains the protection.
    irq_tout_retablir(e);
}

void garde_valider(void) {
    irq_etat e = irq_tout_couper();   // as eeprom.c requires: no interrupt during the erase
    (void)eeprom_effacer_256(EEPROM_PAGE_COMPTEUR);
    irq_tout_retablir(e);
}
