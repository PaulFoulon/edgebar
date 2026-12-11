// SPDX-License-Identifier: GPL-3.0-or-later
#include "hid.h"
#include "../config.h"

#define LO(v) ((uint8_t)((v) & 0xFF))
#define HI(v) ((uint8_t)(((v) >> 8) & 0xFF))

// One finger: down (1 bit) + 3 empty bits + number (4 bits) + X (16 bits) + Y (16 bits) = 5 bytes.
#define DOIGT \
    0x09, 0x22,             /*   Usage (Finger)                       */ \
    0xA1, 0x02,             /*   Collection (Logical)                 */ \
    0x09, 0x42,             /*     Usage (Tip Switch)                 */ \
    0x15, 0x00,             /*     Logical Minimum (0)                */ \
    0x25, 0x01,             /*     Logical Maximum (1)                */ \
    0x75, 0x01,             /*     Report Size (1)                    */ \
    0x95, 0x01,             /*     Report Count (1)                   */ \
    0x81, 0x02,             /*     Input (Data,Var,Abs)               */ \
    0x95, 0x03,             /*     Report Count (3)                   */ \
    0x81, 0x03,             /*     Input (Const): padding             */ \
    0x09, 0x51,             /*     Usage (Contact Identifier)         */ \
    0x25, 0x0F,             /*     Logical Maximum (15)               */ \
    0x75, 0x04,             /*     Report Size (4)                    */ \
    0x95, 0x01,             /*     Report Count (1)                   */ \
    0x81, 0x02,             /*     Input (Data,Var,Abs)               */ \
    0x05, 0x01,             /*     Usage Page (Generic Desktop)       */ \
    0x75, 0x10,             /*     Report Size (16)                   */ \
    0x55, 0x0E,             /*     Unit Exponent (-2)                 */ \
    0x65, 0x11,             /*     Unit (SI linear: cm)               */ \
    0x35, 0x00,             /*     Physical Minimum (0)               */ \
    0x09, 0x30,             /*     Usage (X)                          */ \
    0x26, LO(FL_HID_MAX_X), HI(FL_HID_MAX_X), \
    0x46, LO(FL_PHYS_X), HI(FL_PHYS_X), \
    0x81, 0x02,             /*     Input (Data,Var,Abs)               */ \
    0x09, 0x31,             /*     Usage (Y)                          */ \
    0x26, LO(FL_HID_MAX_Y), HI(FL_HID_MAX_Y), \
    0x46, LO(FL_PHYS_Y), HI(FL_PHYS_Y), \
    0x81, 0x02,             /*     Input (Data,Var,Abs)               */ \
    0x45, 0x00,             /*     Physical Maximum (0): reset        */ \
    0x65, 0x00,             /*     Unit (none)                        */ \
    0x55, 0x00,             /*     Unit Exponent (0)                  */ \
    0x05, 0x0D,             /*     Usage Page (Digitizers)            */ \
    0xC0                    /*   End Collection                       */

const uint8_t hid_desc_tactile[] = {
    0x05, 0x0D,                         // Usage Page (Digitizers)
    0x09, 0x04,                         // Usage (Touch Screen)
    0xA1, 0x01,                         // Collection (Application)
    0x85, FL_RAPPORT_MULTIPOINT,        //   Report ID (13)
    DOIGT, DOIGT, DOIGT, DOIGT, DOIGT, DOIGT, DOIGT, DOIGT, DOIGT, DOIGT,
    0x09, 0x56,                         //   Usage (Scan Time), in 100 µs
    0x55, 0x0C,                         //   Unit Exponent (-4)
    0x66, 0x01, 0x10,                   //   Unit (seconds)
    0x15, 0x00,                         //   Logical Minimum (0)
    0x27, 0xFF, 0xFF, 0x00, 0x00,       //   Logical Maximum (65535)
    0x75, 0x10,                         //   Report Size (16)
    0x95, 0x01,                         //   Report Count (1)
    0x81, 0x02,                         //   Input (Data,Var,Abs)
    0x65, 0x00,                         //   Unit (none)
    0x55, 0x00,                         //   Unit Exponent (0)
    0x09, 0x54,                         //   Usage (Contact Count)
    0x25, FL_MAX_DOIGTS,                //   Logical Maximum (10)
    0x75, 0x08,                         //   Report Size (8)
    0x81, 0x02,                         //   Input (Data,Var,Abs)
    0x85, FL_RAPPORT_MAX_DOIGTS,        //   Report ID (10)
    0x09, 0x55,                         //   Usage (Contact Count Maximum)
    0xB1, 0x02,                         //   Feature (Data,Var,Abs)
    0xC0,                               // End Collection

    0x05, 0x0D,                         // Usage Page (Digitizers)
    0x09, 0x0E,                         // Usage (Device Configuration)
    0xA1, 0x01,                         // Collection (Application)
    0x85, FL_RAPPORT_MODE,              //   Report ID (33)
    0x09, 0x23,                         //   Usage (Device Settings)
    0xA1, 0x02,                         //   Collection (Logical)
    0x09, 0x52,                         //     Usage (Device Mode)
    0x09, 0x53,                         //     Usage (Device Identifier)
    0x15, 0x00,                         //     Logical Minimum (0)
    0x25, 0x0A,                         //     Logical Maximum (10)
    0x75, 0x08,                         //     Report Size (8)
    0x95, 0x02,                         //     Report Count (2)
    0xB1, 0x02,                         //     Feature (Data,Var,Abs)
    0xC0,                               //   End Collection
    0xC0,                               // End Collection
};
const uint16_t hid_desc_tactile_taille = sizeof hid_desc_tactile;

const uint8_t hid_desc_souris[] = {
    0x05, 0x01,                         // Usage Page (Generic Desktop)
    0x09, 0x02,                         // Usage (Mouse)
    0xA1, 0x01,                         // Collection (Application)
    0x85, FL_RAPPORT_SOURIS,            //   Report ID (7)
    0x09, 0x01,                         //   Usage (Pointer)
    0xA1, 0x00,                         //   Collection (Physical)
    0x05, 0x09,                         //     Usage Page (Button)
    0x19, 0x01, 0x29, 0x03,             //     Usage Minimum (1), Maximum (3)
    0x15, 0x00, 0x25, 0x01,             //     Logical Minimum (0), Maximum (1)
    0x75, 0x01, 0x95, 0x03,             //     Report Size (1), Count (3)
    0x81, 0x02,                         //     Input (Data,Var,Abs)
    0x95, 0x05, 0x81, 0x03,             //     5 padding bits
    0x05, 0x01,                         //     Usage Page (Generic Desktop)
    0x75, 0x10, 0x95, 0x01,             //     Report Size (16), Count (1)
    0x09, 0x30,                         //     Usage (X)
    0x26, LO(FL_HID_MAX_X), HI(FL_HID_MAX_X),
    0x81, 0x02,                         //     Input (Data,Var,Abs)
    0x09, 0x31,                         //     Usage (Y)
    0x26, LO(FL_HID_MAX_Y), HI(FL_HID_MAX_Y),
    0x81, 0x02,                         //     Input (Data,Var,Abs)
    0x09, 0x38,                         //     Usage (Wheel)
    0x15, 0x81, 0x25, 0x7F,             //     Logical Minimum (-127), Maximum (127)
    0x75, 0x08, 0x95, 0x01,             //     Report Size (8), Count (1)
    0x81, 0x06,                         //     Input (Data,Var,Rel)
    0xC0,                               //   End Collection
    0xC0,                               // End Collection
};
const uint16_t hid_desc_souris_taille = sizeof hid_desc_souris;

const uint8_t hid_desc_secours[] = {
    0x06, 0x0A, 0xFF,                   // Usage Page (vendor 0xFF0A)
    0x09, 0x01,                         // Usage (1)
    0xA1, 0x01,                         // Collection (Application)
    0x85, FL_RAPPORT_SECOURS_IN,        //   Report ID (0x50): responses
    0x09, 0x01,
    0x15, 0x00, 0x26, 0xFF, 0x00,       //   Logical Minimum (0), Maximum (255)
    0x75, 0x08, 0x95, 0x3F,             //   Report Size (8), Count (63)
    0x81, 0x02,                         //   Input (Data,Var,Abs)
    0x85, FL_RAPPORT_SECOURS_OUT,       //   Report ID (0x51): requests
    0x09, 0x02,
    0x95, 0x3F,                         //   Report Count (63)
    0x91, 0x02,                         //   Output (Data,Var,Abs)
    0xC0,                               // End Collection
};
const uint16_t hid_desc_secours_taille = sizeof hid_desc_secours;

static uint8_t mode = HID_MODE_SOURIS;
static uint8_t dernier_x[2], dernier_y[2];   // last mouse position (to release at the right place)

uint8_t hid_mode(void) { return mode; }

void hid_regler_mode(uint8_t m) {
    if (m == HID_MODE_SOURIS || m == HID_MODE_MULTIPOINT) mode = m;
}

uint16_t hid_echelle(uint16_t v, uint16_t max_brut, uint16_t max_hid) {
    if (max_brut == 0) return 0;
    if (v > max_brut) v = max_brut;
    return (uint16_t)(((uint32_t)v * max_hid + max_brut / 2) / max_brut);
}

static uint16_t poses_avant;                 // fingers down in the previous frame (one bit per number)
static uint16_t leves_attente;               // lifted fingers whose announcement has not been sent yet
static uint16_t leves_inclus;                // lifts placed in the last report built
static fl_contact derniers[16];               // last HID position of each number

void hid_oublier_doigts(void) { poses_avant = 0; leves_attente = 0; leves_inclus = 0; }

// Adds the pending lifts after the k contacts already in out[], up to 10.
static int ajouter_leves(fl_contact out[10], int k) {
    leves_inclus = 0;
    for (int id = 0; id < 16 && k < FL_MAX_DOIGTS; id++) {
        if (!(leves_attente & (1u << id))) continue;
        fl_contact c = derniers[id];
        c.pose = 0;
        out[k++] = c;
        leves_inclus |= (uint16_t)(1u << id);
    }
    return k;
}

int hid_relancer_leves(fl_contact out[10]) { return leves_attente ? ajouter_leves(out, 0) : 0; }
int hid_leves_en_attente(void) { return leves_attente != 0; }
void hid_confirmer_envoi(int envoye) {
    if (envoye) leves_attente &= (uint16_t)~leves_inclus;
    leves_inclus = 0;
}

int hid_suivre(const fl_contact *bruts, int n, uint16_t max_x, uint16_t max_y, fl_contact out[10]) {
    uint16_t poses = 0;
    int k = 0;
    for (int i = 0; i < n && k < FL_MAX_DOIGTS; i++) {
        if (!bruts[i].pose) continue;
        uint8_t id = bruts[i].id & 0x0F;
        if (poses & (1u << id)) continue;    // duplicate number in a frame: ignored
        poses |= (uint16_t)(1u << id);
        fl_contact c = { 1, id, hid_echelle(bruts[i].x, max_x, FL_HID_MAX_X), hid_echelle(bruts[i].y, max_y, FL_HID_MAX_Y) };
        derniers[id] = c;
        out[k++] = c;
    }
    // Lifts: those of this frame are added to those whose announcement has not been sent yet; a finger put down
    // again in the meantime no longer needs to be announced as lifted.
    leves_attente = (uint16_t)((leves_attente | (poses_avant & (uint16_t)~poses)) & (uint16_t)~poses);
    poses_avant = poses;
    return ajouter_leves(out, k);
}

int hid_rapport_multipoint(const fl_contact *c, int n, uint16_t temps, uint8_t out[54]) {
    for (int i = 0; i < FL_TAILLE_MULTIPOINT; i++) out[i] = 0;
    out[0] = FL_RAPPORT_MULTIPOINT;
    if (n > FL_MAX_DOIGTS) n = FL_MAX_DOIGTS;
    for (int i = 0; i < n; i++) {
        uint8_t *o = out + 1 + i * 5;
        o[0] = (uint8_t)((c[i].pose ? 1 : 0) | ((c[i].id & 0x0F) << 4));
        o[1] = LO(c[i].x); o[2] = HI(c[i].x);
        o[3] = LO(c[i].y); o[4] = HI(c[i].y);
    }
    out[51] = LO(temps); out[52] = HI(temps);
    out[53] = (uint8_t)n;   // contacts described in this report (down, or lifted for the last time)
    return FL_TAILLE_MULTIPOINT;
}

int hid_rapport_souris(const fl_contact *c, int n, uint8_t out[7]) {
    for (int i = 0; i < FL_TAILLE_SOURIS; i++) out[i] = 0;
    out[0] = FL_RAPPORT_SOURIS;
    for (int i = 0; i < n; i++) {
        if (!c[i].pose) continue;
        out[1] = 0x01;                                    // button 1 while the finger is down
        dernier_x[0] = LO(c[i].x); dernier_x[1] = HI(c[i].x);
        dernier_y[0] = LO(c[i].y); dernier_y[1] = HI(c[i].y);
        break;
    }
    out[2] = dernier_x[0]; out[3] = dernier_x[1];         // released: last known position
    out[4] = dernier_y[0]; out[5] = dernier_y[1];
    return FL_TAILLE_SOURIS;
}

int hid_lire_fonction(uint8_t numero, uint8_t *out, int max) {
    if (numero == FL_RAPPORT_MAX_DOIGTS && max >= 2) { out[0] = numero; out[1] = FL_MAX_DOIGTS; return 2; }
    if (numero == FL_RAPPORT_MODE && max >= 3)       { out[0] = numero; out[1] = mode; out[2] = 0; return 3; }
    return -1;
}

int hid_ecrire_fonction(const uint8_t *data, int n) {
    if (n >= 2 && data[0] == FL_RAPPORT_MODE) { hid_regler_mode(data[1]); return 1; }
    return 0;
}
