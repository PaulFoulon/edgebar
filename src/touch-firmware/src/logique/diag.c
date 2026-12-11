// SPDX-License-Identifier: GPL-3.0-or-later
#include "diag.h"

static void le16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void le32(uint8_t *p, uint32_t v) { le16(p, (uint16_t)v); le16(p + 2, (uint16_t)(v >> 16)); }

void diag_serialiser_temps(const volatile fl_diag_temps *t, uint8_t rep[64]) {
    rep[3] = 0x10 | DIAG_VERSION_TEMPS;
    rep[4] = t->active;
    le32(rep + 5, t->depuis_ms);
    le32(rep + 9, t->attente_10ms_us);
    le32(rep + 13, t->reset_us);
    le32(rep + 17, t->init_us);
    le32(rep + 21, t->balayage_us);
    le32(rep + 25, t->interruptions_usb);
    le32(rep + 29, t->tours_boucle);
    rep[33] = t->iter_par_us;
    le32(rep + 34, t->lecture_trame_us);
    rep[38] = t->i2c_demi_periode_us;
}

void diag_serialiser(const volatile fl_diag *d, uint8_t rep[64]) {
    rep[3] = DIAG_VERSION;
    rep[4] = d->pret;
    rep[5] = (uint8_t)d->resultat;
    rep[6] = d->etape;
    rep[7] = d->adresse;
    rep[8] = (uint8_t)d->type;
    le16(rep + 9, d->max_x);
    le16(rep + 11, d->max_y);
    le16(rep + 13, d->demarrages);
    for (int i = 0; i < 6; i++) rep[15 + i] = d->identite[i];
    rep[21] = d->id_sans_reponse;
    rep[22] = d->deblocages;
    for (int i = 23; i <= 26; i++) rep[i] = 0;    // reserved
    rep[27] = d->niveaux_repos;
    rep[28] = d->niveaux_apres_reset;
    rep[29] = d->niveaux_maintenant;
    rep[30] = d->balayages;
    for (int i = 0; i < 16; i++) rep[31 + i] = d->carte[i];
    le16(rep + 47, d->interruptions);
    le16(rep + 49, d->trames_lues);
    le16(rep + 51, d->trames_avec_contacts);
    le16(rep + 53, d->erreurs_bus);
    le16(rep + 55, d->rapports_envoyes);
    rep[57] = d->rapports_abandonnes;
    rep[58] = (uint8_t)((d->usb_configure ? 0x80 : 0) | (d->mode_hid & 0x7F));
    for (int i = 0; i < 5; i++) rep[59 + i] = d->trame[i];
}
