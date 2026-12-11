// SPDX-License-Identifier: GPL-3.0-or-later
// HID descriptors and reports of the touch panel: 10-finger touch screen, absolute mouse, rescue interface.
// Report layout identical to the original touch panel (EdgeBar and the touch listening tools decode it),
// but descriptors written from scratch.
//
// Behavior, like the "-dm" firmware confirmed on the Edge:
//   - by default, MOUSE mode: one finger, report no. 7 (a Mac without EdgeBar keeps a usable touch screen);
//   - "Device Mode" = 2 (feature report no. 33): MULTI-TOUCH mode, report no. 13;
//   - "Device Mode" = 0: back to mouse mode.
// Windows sends "Device Mode" = 2 to touch screens by itself: it therefore gets multi-touch.
#pragma once
#include <stdint.h>

typedef struct {
    uint8_t  pose;   // 1 = finger down
    uint8_t  id;     // finger number (0–15)
    uint16_t x, y;   // HID coordinates: 0–16383, 0–9599
} fl_contact;

enum { HID_MODE_SOURIS = 0, HID_MODE_MULTIPOINT = 2 };

extern const uint8_t hid_desc_tactile[];   extern const uint16_t hid_desc_tactile_taille;
extern const uint8_t hid_desc_souris[];    extern const uint16_t hid_desc_souris_taille;
extern const uint8_t hid_desc_secours[];   extern const uint16_t hid_desc_secours_taille;

uint8_t hid_mode(void);
void    hid_regler_mode(uint8_t mode);     // unknown values ignored

// Scaling: raw (0..max_brut) → HID (0..max_hid), rounded, clamped.
uint16_t hid_echelle(uint16_t v, uint16_t max_brut, uint16_t max_hid);

// Raw contacts from the controller (0..max_x, 0..max_y) → HID contacts: scaling, fingers down, then the fingers
// lifted with pose = 0 (at their last position). Returns the number of contacts.
// A lift stays "pending" until hid_confirmer_envoi(1) has confirmed that the report containing it was sent:
// a lost report (USB endpoint busy), or a lift that found no room among 10 contacts, is therefore announced
// again, at the next frame or by hid_relancer_leves (without a new frame). Without this: a stuck mouse button.
int hid_suivre(const fl_contact *bruts, int n, uint16_t max_x, uint16_t max_y, fl_contact out[10]);
int  hid_relancer_leves(fl_contact out[10]);   // pending lifts only; 0 if there are none
int  hid_leves_en_attente(void);
void hid_confirmer_envoi(int envoye);          // after each report built by hid_suivre / hid_relancer_leves
void hid_oublier_doigts(void);

// Multi-touch report no. 13 (54 bytes). Lifted contacts appear in it with pose = 0.
int hid_rapport_multipoint(const fl_contact *c, int n, uint16_t temps_balayage, uint8_t out[54]);
// Mouse report no. 7 (7 bytes): first finger down, or button released at the last position.
int hid_rapport_souris(const fl_contact *c, int n, uint8_t out[7]);

// Feature reports (GET_REPORT / SET_REPORT on the touch interface).
// Returns the length written to out, or -1 if the report does not exist.
int  hid_lire_fonction(uint8_t numero, uint8_t *out, int max);
// Returns 1 if the report is known and accepted.
int  hid_ecrire_fonction(const uint8_t *data, int n);
