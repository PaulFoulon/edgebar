// SPDX-License-Identifier: GPL-3.0-or-later
#include "usb_ctrl.h"
#include "hid.h"
#include "../config.h"

#define LO(v) ((uint8_t)((v) & 0xFF))
#define HI(v) ((uint8_t)(((v) >> 8) & 0xFF))

const uint8_t usb_desc_appareil[18] = {
    18, 0x01,                   // bLength, DEVICE
    0x10, 0x01,                 // USB 1.1 (full speed)
    0x00, 0x00, 0x00,           // class defined per interface
    64,                         // endpoint 0 size
    LO(FL_VID), HI(FL_VID), LO(FL_PID), HI(FL_PID),
    LO(FL_BCD_DEVICE), HI(FL_BCD_DEVICE),
    1, 2, 3,                    // strings: manufacturer, product, serial number
    1,                          // one configuration
};

#define IFACE(num, neps) 9, 0x04, num, 0, neps, 0x03, 0x00, 0x00, 0
#define HIDD(t)          9, 0x21, 0x11, 0x01, 0x00, 1, 0x22, LO(t), HI(t)
#define EP(adr, taille)  7, 0x05, adr, 0x03, LO(taille), HI(taille), 1     // interrupt, 1 ms

// Configuration template. The lengths of the report descriptors (defined in hid.c) are copied into it
// on the first request: C does not allow using them here as compile-time constants.
static const uint8_t config_modele[91] = {
    9, 0x02, 91, 0, 3, 1, 0, 0xA0, 50,         // 91 bytes, 3 interfaces, bus-powered, 100 mA
    IFACE(0, 1), HIDD(0), EP(0x80 | USB_EP_TACTILE, 64),
    IFACE(1, 1), HIDD(0), EP(0x80 | USB_EP_SOURIS, 8),
    IFACE(2, 2), HIDD(0), EP(0x80 | USB_EP_SECOURS, 64), EP(USB_EP_SECOURS, 64),
};
static uint8_t config_remplie[91];

// Position of the report descriptor lengths (wDescriptorLength bytes) in the configuration.
#define POS_HID0 (9 + 9 + 7)
#define POS_HID1 (9 + 25 + 9 + 7)
#define POS_HID2 (9 + 50 + 9 + 7)

const uint8_t *usb_ctrl_config(void) {
    if (config_remplie[0] == 0) {
        for (int i = 0; i < 91; i++) config_remplie[i] = config_modele[i];
        config_remplie[POS_HID0] = LO(hid_desc_tactile_taille);  config_remplie[POS_HID0 + 1] = HI(hid_desc_tactile_taille);
        config_remplie[POS_HID1] = LO(hid_desc_souris_taille);   config_remplie[POS_HID1 + 1] = HI(hid_desc_souris_taille);
        config_remplie[POS_HID2] = LO(hid_desc_secours_taille);  config_remplie[POS_HID2 + 1] = HI(hid_desc_secours_taille);
    }
    return config_remplie;
}

// Strings in UTF-16LE (ASCII only), built on request.
static const char *const chaines[] = { 0, "EdgeBar", "Touch panel (open-source)", "FL0001" };
static uint8_t tampon_chaine[2 + 2 * 40];

static uint16_t chaine(uint8_t index) {
    if (index == 0) { tampon_chaine[0] = 4; tampon_chaine[1] = 0x03; tampon_chaine[2] = 0x09; tampon_chaine[3] = 0x04; return 4; }
    if (index >= sizeof chaines / sizeof *chaines) return 0;
    const char *s = chaines[index];
    int n = 0;
    while (s[n] && n < 40) { tampon_chaine[2 + 2 * n] = (uint8_t)s[n]; tampon_chaine[3 + 2 * n] = 0; n++; }
    tampon_chaine[0] = (uint8_t)(2 + 2 * n); tampon_chaine[1] = 0x03;
    return tampon_chaine[0];
}

static uint8_t adresse_attente, configuration;
static uint8_t requete_en_cours, rapport_en_cours, type_rapport_en_cours, interface_en_cours;
static uint8_t tampon_reponse[64];

uint8_t usb_ctrl_adresse_en_attente(void) { uint8_t a = adresse_attente; adresse_attente = 0; return a; }
uint8_t usb_ctrl_configuration(void) { return configuration; }
// Bus reset (new host, or wake-up): the touch panel starts again as at power-on, in mouse mode; a host that
// wants multi-touch asks for it again ("Device Mode"), as Windows, Linux and EdgeBar do each time it is plugged in.
void    usb_ctrl_reinitialiser(void) {
    adresse_attente = 0; configuration = 0; requete_en_cours = 0;
    hid_regler_mode(HID_MODE_SOURIS);
    hid_oublier_doigts();
}

static ctrl_reponse envoyer(const uint8_t *d, uint16_t n, uint16_t wlength, const uint8_t **data, uint16_t *len) {
    *data = d; *len = n < wlength ? n : wlength;
    return CTRL_ENVOI;
}

ctrl_reponse usb_ctrl_setup(const uint8_t s[8], const uint8_t **data, uint16_t *len) {
    uint8_t  type = s[0], req = s[1];
    uint16_t valeur = (uint16_t)(s[2] | (s[3] << 8)), index = (uint16_t)(s[4] | (s[5] << 8));
    uint16_t wlength = (uint16_t)(s[6] | (s[7] << 8));
    *data = 0; *len = 0;
    requete_en_cours = 0;

    // Standard requests
    if ((type & 0x60) == 0x00) {
        switch (req) {
        case 0x06: {                                   // GET_DESCRIPTOR
            uint8_t dt = HI(valeur), di = LO(valeur);
            if (dt == 0x01) return envoyer(usb_desc_appareil, 18, wlength, data, len);
            if (dt == 0x02) return envoyer(usb_ctrl_config(), 91, wlength, data, len);
            if (dt == 0x03) { uint16_t n = chaine(di); return n ? envoyer(tampon_chaine, n, wlength, data, len) : CTRL_REFUS; }
            if (dt == 0x22) {                          // HID report descriptor of interface "index"
                if (index == 0) return envoyer(hid_desc_tactile, hid_desc_tactile_taille, wlength, data, len);
                if (index == 1) return envoyer(hid_desc_souris, hid_desc_souris_taille, wlength, data, len);
                if (index == 2) return envoyer(hid_desc_secours, hid_desc_secours_taille, wlength, data, len);
                return CTRL_REFUS;
            }
            if (dt == 0x21 && index <= 2) {            // HID descriptor alone
                static const uint8_t pos[3] = { 9 + 9, 9 + 25 + 9, 9 + 50 + 9 };
                return envoyer(usb_ctrl_config() + pos[index], 9, wlength, data, len);
            }
            return CTRL_REFUS;
        }
        case 0x05: adresse_attente = LO(valeur) & 0x7F; return CTRL_ACCUSE;          // SET_ADDRESS
        case 0x09: configuration = LO(valeur); hid_oublier_doigts(); return CTRL_ACCUSE;  // SET_CONFIGURATION
        case 0x08: tampon_reponse[0] = configuration; return envoyer(tampon_reponse, 1, wlength, data, len);
        case 0x00: tampon_reponse[0] = 0; tampon_reponse[1] = 0; return envoyer(tampon_reponse, 2, wlength, data, len);
        case 0x0A: tampon_reponse[0] = 0; return envoyer(tampon_reponse, 1, wlength, data, len);  // GET_INTERFACE
        case 0x0B: case 0x01: case 0x03: return CTRL_ACCUSE;   // SET_INTERFACE, CLEAR/SET_FEATURE
        default: return CTRL_REFUS;
        }
    }

    // HID class requests, addressed to an interface
    if ((type & 0x60) == 0x20 && (type & 0x1F) == 0x01) {
        uint8_t num = LO(valeur), rt = HI(valeur);   // report number, type (1 input, 2 output, 3 feature)
        switch (req) {
        case 0x01: {                                   // GET_REPORT
            if (index == 0 && rt == 3) {
                int n = hid_lire_fonction(num, tampon_reponse, sizeof tampon_reponse);
                return n > 0 ? envoyer(tampon_reponse, (uint16_t)n, wlength, data, len) : CTRL_REFUS;
            }
            return CTRL_REFUS;
        }
        case 0x09:                                     // SET_REPORT: data follows
            requete_en_cours = 0x09; rapport_en_cours = num; type_rapport_en_cours = rt; interface_en_cours = (uint8_t)index;
            return wlength ? CTRL_RECEPTION : CTRL_ACCUSE;
        case 0x0A: case 0x0B: return CTRL_ACCUSE;      // SET_IDLE, SET_PROTOCOL
        case 0x02: tampon_reponse[0] = 0; return envoyer(tampon_reponse, 1, wlength, data, len);  // GET_IDLE
        case 0x03: tampon_reponse[0] = 1; return envoyer(tampon_reponse, 1, wlength, data, len);  // GET_PROTOCOL
        default: return CTRL_REFUS;
        }
    }
    return CTRL_REFUS;
}

void usb_ctrl_donnees(const uint8_t *d, int n) {
    if (requete_en_cours != 0x09) return;
    requete_en_cours = 0;
    if (interface_en_cours == 0 && type_rapport_en_cours == 3) { hid_ecrire_fonction(d, n); return; }
    if (interface_en_cours == 2 && type_rapport_en_cours == 2 && rapport_en_cours == FL_RAPPORT_SECOURS_OUT)
        fl_question_secours(d, n);
    (void)rapport_en_cours;
}
