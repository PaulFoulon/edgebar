// SPDX-License-Identifier: GPL-3.0-or-later
#include "oth.h"

static uint8_t plus_un(uint8_t v) { return v == 0xFF ? v : (uint8_t)(v + 1); }

int oth_decoder_7(const uint8_t *p, int nb_annonces, fl_contact *c) {
    for (int i = 0; i < 10; i++, p += 7) {
        c[i].pose = (uint8_t)(i < nb_annonces && (p[0] & 0xC0) == 0);
        c[i].id = p[0] & 0x0F;
        c[i].x = (uint16_t)(p[1] | ((p[2] & 0x0F) << 8));
        c[i].y = (uint16_t)((p[2] & 0xF0) | (p[3] << 8));
    }
    return 10;
}

int oth_balayer(const oth_bus *b, uint8_t carte[16]) {
    int n = 0;
    for (int i = 0; i < 16; i++) carte[i] = 0;
    for (uint8_t a = 0x02; a <= 0x7F; a++)
        if (b->sonder(a) == 0) { carte[a >> 3] |= (uint8_t)(1u << (a & 7)); n++; }
    return n;
}

int oth_init(oth_etat *e, const oth_bus *b) {
    e->adresse = 0; e->type = -1; e->max_x = e->max_y = 0;
    e->etape = OTH_ETAPE_BALAYAGE;
    for (int i = 0; i < 6; i++) e->identite[i] = 0;
    e->id_sans_reponse = 0;

    // 1. Scan: first 7-bit address that acknowledges (like the original firmware, from 0x02 to 0x7F).
    for (uint8_t a = 0x02; a <= 0x7F; a++) {
        if (b->sonder(a) == 0) { e->adresse = a; break; }
        b->attendre_ms(1);
    }
    if (!e->adresse) return OTH_ERR_AUCUN;
    if (e->adresse != OTH_ADRESSE_YT7875) return OTH_ERR_ADRESSE;

    // 2. Like the original: direct read of 30 bytes, without any command or check (it only prints them).
    e->etape = OTH_ETAPE_IDENTITE;
    uint8_t id[30];
    if (b->lire(e->adresse, id, 30) == 0) for (int i = 0; i < 6; i++) e->identite[i] = id[i];
    else e->id_sans_reponse = plus_un(e->id_sans_reponse);

    // 3. Fixed range.
    e->type = OTH_TYPE_YT7875;
    e->max_x = OTH_YT7875_MAX_X;
    e->max_y = OTH_YT7875_MAX_Y;
    e->etape = OTH_ETAPE_PRET;
    return OTH_OK;
}

int oth_trame(oth_etat *e, const oth_bus *b, fl_contact bruts[10]) {
    uint8_t p[OTH_TAILLE_TRAME];
    if (b->lire(e->adresse, p, OTH_TAILLE_TRAME)) return OTH_ERR_BUS;
    for (int i = 0; i < 5; i++) e->trame[i] = p[4 + i];
    if (p[4] > 10) return 0;                     // like the original: frame ignored
    return oth_decoder_7(p + 5, p[4], bruts);
}
