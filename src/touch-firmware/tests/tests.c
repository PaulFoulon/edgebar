// SPDX-License-Identifier: GPL-3.0-or-later
// Offline tests of the firmware logic, built and run on the Mac (tests/run.sh).
// No access to the display: the touch controller is simulated.
#include <stdio.h>
#include <string.h>
#include "../src/config.h"
#include "../src/logique/secours.h"
#include "../src/logique/diag.h"
#include "../src/logique/hid.h"
#include "../src/logique/oth.h"
#include "../src/logique/usb_ctrl.h"
#include "../src/logique/essai.h"

static int echecs, total;
#define VERIFIE(cond, ...) do { total++; if (!(cond)) { echecs++; printf("FAILED %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

// ---------- rescue interface ----------
static uint8_t derniere_question[64]; static int n_derniere_question;
void fl_question_secours(const uint8_t *d, int n) { memcpy(derniere_question, d, (size_t)n); n_derniere_question = n; }

static void test_secours(void) {
    uint8_t rep[64]; int n;
    uint8_t q0[64] = { 0x51, 0xFB, 0x00 }, q1[64] = { 0x51, 0xFB, 0x01 }, q2[64] = { 0x51, 0xFB, 0x02 };
    uint8_t q3[64] = { 0x51, 0xFB, 0x07 }, q4[64] = { 0x51, 0x12, 0x00 };
    VERIFIE(secours_traiter(q0, 64, rep, &n) == SECOURS_RIEN && n == 64 && rep[0] == 0x50 && rep[1] == 0xA1 && rep[2] == 0x01, "FB 00 → 50 A1 01");
    VERIFIE(secours_traiter(q1, 64, rep, &n) == SECOURS_ENTRER_IAP && rep[0] == 0x50 && rep[1] == 0xA1 && rep[2] == 0x02, "FB 01 → 50 A1 02 + bootloader");
    VERIFIE(secours_traiter(q2, 64, rep, &n) == SECOURS_RIEN && rep[0] == 0x50 && memcmp(rep + 1, FL_VERSION, strlen(FL_VERSION)) == 0, "FB 02 → 50 + version");
    VERIFIE(strlen(FL_VERSION) <= 20, "version of 20 characters at most");
    VERIFIE(secours_traiter(q3, 64, rep, &n) == SECOURS_RIEN && rep[1] == 0xB1 && rep[2] == 0x00, "FB 07 → refused");
    VERIFIE(secours_traiter(q4, 64, rep, &n) == SECOURS_RIEN && rep[1] == 0xB1, "without FB → refused");
    VERIFIE(secours_traiter(q1, 2, rep, &n) == SECOURS_RIEN && rep[1] == 0xB1, "request too short → refused, no switch to the bootloader");
    uint8_t q10[64] = { 0x51, 0xFB, 0x10 };
    VERIFIE(secours_traiter(q10, 64, rep, &n) == SECOURS_VALIDER && rep[1] == 0xA1 && rep[2] == 0x10, "FB 10 → trial confirmed");
    uint8_t q11[64] = { 0x51, 0xFB, 0x11 }, q12[64] = { 0x51, 0xFB, 0x12 };
    VERIFIE(secours_traiter(q11, 64, rep, &n) == SECOURS_DIAG && n == 64 && rep[0] == 0x50 && rep[1] == 0xA1 && rep[2] == 0x11, "FB 11 → diagnostics");
    VERIFIE(secours_traiter(q12, 64, rep, &n) == SECOURS_RIEN && rep[1] == 0xB1, "FB 12 → refused");
}

static void test_essai(void) {
    essai_demarrer(0);
    int declenche = 0; for (int i = 0; i < 1000; i++) declenche |= essai_tic();
    VERIFIE(!declenche && !essai_en_cours(), "final image: never an automatic return");

    essai_demarrer(3);
    VERIFIE(essai_en_cours() && essai_tic() == 0 && essai_tic() == 0 && essai_tic() == 1, "not confirmed: back to the bootloader on the 3rd tick");
    VERIFIE(essai_tic() == 1, "if the return fails, it is tried again on the next tick");

    essai_demarrer(60);
    for (int i = 0; i < 10; i++) essai_tic();
    essai_valider();
    declenche = 0; for (int i = 0; i < 1000; i++) declenche |= essai_tic();
    VERIFIE(!declenche && !essai_en_cours(), "confirmed before the deadline: no more automatic return");

    VERIFIE(essai_demarrages(0xFF) == 0 && essai_demarrages(0x7F) == 1 && essai_demarrages(0x3F) == 2 && essai_demarrages(0x00) == 8, "thermometer counter decoded");
    VERIFIE(essai_demarrages(0xAA) == 8 && essai_demarrages(0x7E) == 8, "unexpected pattern counted as the maximum");
    uint8_t v = 0xFF; for (int i = 0; i < 3; i++) v = essai_compteur_plus_un(v);
    VERIFIE(v == 0x1F && essai_demarrages(v) == 3, "three increments: 0x1F = 3 boots");
}

// ---------- scaling and reports ----------
static void test_hid(void) {
    VERIFIE(hid_echelle(0, 2559, FL_HID_MAX_X) == 0, "X 0 → 0");
    VERIFIE(hid_echelle(2559, 2559, FL_HID_MAX_X) == 16383, "X 2559 → 16383 (not 16384 like the factory firmware)");
    VERIFIE(hid_echelle(719, 719, FL_HID_MAX_Y) == 9599, "Y 719 → 9599");
    VERIFIE(hid_echelle(5000, 2559, FL_HID_MAX_X) == 16383, "out-of-range value clamped");
    VERIFIE(hid_echelle(10, 0, FL_HID_MAX_X) == 0, "empty range without division by zero");

    fl_contact c[2] = { { 1, 3, 1000, 2000 }, { 1, 7, 16383, 9599 } };
    uint8_t r[54];
    VERIFIE(hid_rapport_multipoint(c, 2, 0x1234, r) == 54, "report 13: 54 bytes");
    VERIFIE(r[0] == 13, "report ID 13");
    // Same layout as EdgeBar reads it (Multitouch.swift): offset = 1 + finger × 5
    VERIFIE((r[1] & 1) == 1 && (r[1] >> 4) == 3 && (r[2] | r[3] << 8) == 1000 && (r[4] | r[5] << 8) == 2000, "finger 0 readable by the app");
    VERIFIE((r[6] >> 4) == 7 && (r[7] | r[8] << 8) == 16383 && (r[9] | r[10] << 8) == 9599, "finger 1 readable by the app");
    VERIFIE(r[51] == 0x34 && r[52] == 0x12 && r[53] == 2, "scan time and contact count");

    uint8_t s[7];
    VERIFIE(hid_rapport_souris(c, 2, s) == 7 && s[0] == 7 && s[1] == 1 && (s[2] | s[3] << 8) == 1000 && (s[4] | s[5] << 8) == 2000, "mouse: 1st finger, button down");
    fl_contact leve[1] = { { 0, 3, 0, 0 } };
    hid_rapport_souris(leve, 1, s);
    VERIFIE(s[1] == 0 && (s[2] | s[3] << 8) == 1000, "mouse: released at the last position");

    VERIFIE(hid_mode() == HID_MODE_SOURIS, "mouse mode by default");
    uint8_t m2[3] = { 33, 2, 0 }, m0[3] = { 33, 0, 0 }, m9[3] = { 33, 9, 0 };
    VERIFIE(hid_ecrire_fonction(m2, 3) == 1 && hid_mode() == HID_MODE_MULTIPOINT, "Device Mode 2 → multi-touch");
    hid_ecrire_fonction(m9, 3);
    VERIFIE(hid_mode() == HID_MODE_MULTIPOINT, "unknown Device Mode ignored");
    VERIFIE(hid_ecrire_fonction(m0, 3) == 1 && hid_mode() == HID_MODE_SOURIS, "Device Mode 0 → mouse");
    uint8_t f[4];
    VERIFIE(hid_lire_fonction(10, f, 4) == 2 && f[1] == 10, "report 10: 10 fingers at most");

    // Tracking: a lifted finger is announced once with pose = 0
    hid_oublier_doigts();
    fl_contact b1[2] = { { 1, 0, 2559, 719 }, { 1, 1, 0, 0 } }, out[10];
    VERIFIE(hid_suivre(b1, 2, 2559, 719, out) == 2 && out[0].x == 16383 && out[0].y == 9599, "two fingers, scaled");
    fl_contact b2[2] = { { 1, 0, 2559, 719 }, { 0, 1, 0, 0 } };
    int k = hid_suivre(b2, 2, 2559, 719, out);
    VERIFIE(k == 2 && out[1].id == 1 && out[1].pose == 0, "finger 1 lift announced");
    hid_confirmer_envoi(1);
    VERIFIE(hid_suivre(b2, 2, 2559, 719, out) == 1 && !hid_leves_en_attente(), "sending confirmed: no longer announced");
    hid_confirmer_envoi(1);

    // Found in code review: a lift whose report was not sent is announced again
    fl_contact b3[1] = { { 0, 0, 0, 0 } };
    k = hid_suivre(b3, 1, 2559, 719, out);             // finger 0 lifted; the report is lost (endpoint busy)
    VERIFIE(k == 1 && out[0].id == 0 && !out[0].pose, "finger 0 lift announced");
    hid_confirmer_envoi(0);
    VERIFIE(hid_leves_en_attente(), "report lost: the lift stays pending");
    k = hid_relancer_leves(out);                       // without a new frame (the controller is silent)
    VERIFIE(k == 1 && out[0].id == 0 && !out[0].pose && out[0].x == 16383, "resent without a frame: lift at its last position");
    hid_confirmer_envoi(1);
    VERIFIE(!hid_leves_en_attente() && hid_relancer_leves(out) == 0, "resend sent: nothing pending any more");

    // 10 fingers down and an 11th ID lifted in the same frame: no room, announced in the next frame
    hid_oublier_doigts();
    fl_contact d11[11];
    for (int i = 0; i < 11; i++) { d11[i].pose = 1; d11[i].id = (uint8_t)i; d11[i].x = (uint16_t)(100 * i); d11[i].y = 50; }
    hid_suivre(d11, 10, 2559, 719, out); hid_confirmer_envoi(1);               // IDs 0 to 9 down
    fl_contact d12[10];
    for (int i = 0; i < 10; i++) d12[i] = d11[i + 1];                          // ID 0 lifted, ID 10 down: 10 down
    k = hid_suivre(d12, 10, 2559, 719, out);
    VERIFIE(k == 10 && hid_leves_en_attente(), "10 down + 1 lifted: the lift waits, for lack of room");
    hid_confirmer_envoi(1);
    VERIFIE(hid_leves_en_attente(), "the lift left out stays pending even though the report was sent");
    k = hid_suivre(d12, 9, 2559, 719, out);            // ID 10 lifted in turn: a free slot
    int vu0 = 0; for (int i = 0; i < k; i++) if (out[i].id == 0 && !out[i].pose) vu0 = 1;
    VERIFIE(vu0, "next frame: the lift of ID 0 is finally announced");
    hid_confirmer_envoi(1);

    // Finger put down again before its lift was sent: no longer announced as lifted
    hid_oublier_doigts();
    fl_contact e1[1] = { { 1, 3, 10, 10 } }, e0[1] = { { 0, 3, 10, 10 } };
    hid_suivre(e1, 1, 2559, 719, out); hid_confirmer_envoi(1);
    hid_suivre(e0, 1, 2559, 719, out); hid_confirmer_envoi(0);   // lift lost
    k = hid_suivre(e1, 1, 2559, 719, out);
    VERIFIE(k == 1 && out[0].pose && !hid_leves_en_attente(), "finger down again: its lost lift is no longer announced");
    hid_confirmer_envoi(1);
    hid_oublier_doigts();
}

// ---------- descriptors ----------
static int parcourir_hid(const uint8_t *d, int n, int *profondeur_max) {
    int prof = 0; *profondeur_max = 0;
    for (int i = 0; i < n; ) {
        uint8_t b = d[i];
        int taille = b & 3; if (taille == 3) taille = 4;
        if (b == 0xA1 && i + 1 < n) { prof++; if (prof > *profondeur_max) *profondeur_max = prof; }
        if (b == 0xC0) prof--;
        if (prof < 0) return -1;
        i += 1 + taille;
        if (i > n) return -1;
    }
    return prof;
}

static void test_descripteurs(void) {
    int pmax;
    VERIFIE(parcourir_hid(hid_desc_tactile, hid_desc_tactile_taille, &pmax) == 0, "touch descriptor balanced");
    VERIFIE(parcourir_hid(hid_desc_souris, hid_desc_souris_taille, &pmax) == 0, "mouse descriptor balanced");
    VERIFIE(parcourir_hid(hid_desc_secours, hid_desc_secours_taille, &pmax) == 0, "rescue descriptor balanced");
    VERIFIE(hid_desc_secours[0] == 0x06 && hid_desc_secours[1] == 0x0A && hid_desc_secours[2] == 0xFF, "page 0xFF0A (looked up by EdgeBar)");

    const uint8_t *cfg = usb_ctrl_config();
    VERIFIE(cfg[2] == 91 && cfg[3] == 0 && cfg[4] == 3, "configuration: 91 bytes, 3 interfaces");
    int somme = 0, nb_iface = 0, nb_ep = 0;
    for (int i = 0; i < 91; i += cfg[i]) {
        if (cfg[i] == 0) { somme = -1; break; }
        somme += cfg[i];
        if (cfg[i + 1] == 0x04) nb_iface++;
        if (cfg[i + 1] == 0x05) nb_ep++;
        if (cfg[i + 1] == 0x21) {
            uint16_t l = (uint16_t)(cfg[i + 7] | cfg[i + 8] << 8);
            VERIFIE(l == hid_desc_tactile_taille || l == hid_desc_souris_taille || l == hid_desc_secours_taille, "HID report length copied in");
        }
    }
    VERIFIE(somme == 91 && nb_iface == 3 && nb_ep == 4, "consistent descriptor chain (%d bytes, %d interfaces, %d endpoints)", somme, nb_iface, nb_ep);
    VERIFIE(usb_desc_appareil[8] == 0xC0 && usb_desc_appareil[9] == 0x27 && usb_desc_appareil[10] == 0x59 && usb_desc_appareil[11] == 0x08, "VID:PID 27C0:0859");
}

static void test_ctrl(void) {
    const uint8_t *d; uint16_t n;
    uint8_t get_dev[8] = { 0x80, 0x06, 0x00, 0x01, 0, 0, 0x40, 0 };
    VERIFIE(usb_ctrl_setup(get_dev, &d, &n) == CTRL_ENVOI && n == 18 && d[0] == 18, "GET_DESCRIPTOR device");
    uint8_t get_cfg9[8] = { 0x80, 0x06, 0x00, 0x02, 0, 0, 9, 0 };
    VERIFIE(usb_ctrl_setup(get_cfg9, &d, &n) == CTRL_ENVOI && n == 9, "configuration limited by wLength");
    uint8_t get_ser[8] = { 0x80, 0x06, 0x03, 0x03, 0x09, 0x04, 0xFF, 0 };
    VERIFIE(usb_ctrl_setup(get_ser, &d, &n) == CTRL_ENVOI && n == d[0] && d[1] == 3, "string 3 (serial number)");
    uint8_t get_ser28[8] = { 0x80, 0x06, 0x03, 0x03, 0x09, 0x04, 28, 0 };
    VERIFIE(usb_ctrl_setup(get_ser28, &d, &n) == CTRL_ENVOI && hid_mode() == HID_MODE_SOURIS, "28-byte request (like macOS): no effect on the mode");
    uint8_t get_rep[8] = { 0x81, 0x06, 0x00, 0x22, 2, 0, 0xFF, 0 };
    VERIFIE(usb_ctrl_setup(get_rep, &d, &n) == CTRL_ENVOI && n == hid_desc_secours_taille, "report descriptor of interface 2");
    uint8_t set_adr[8] = { 0x00, 0x05, 0x2A, 0, 0, 0, 0, 0 };
    VERIFIE(usb_ctrl_setup(set_adr, &d, &n) == CTRL_ACCUSE && usb_ctrl_adresse_en_attente() == 0x2A && usb_ctrl_adresse_en_attente() == 0, "SET_ADDRESS applied only once");
    uint8_t set_cfg[8] = { 0x00, 0x09, 1, 0, 0, 0, 0, 0 };
    VERIFIE(usb_ctrl_setup(set_cfg, &d, &n) == CTRL_ACCUSE && usb_ctrl_configuration() == 1, "SET_CONFIGURATION");

    // SET_REPORT feature 33 on interface 0 (what EdgeBar does)
    uint8_t set_mode[8] = { 0x21, 0x09, 33, 0x03, 0, 0, 3, 0 }, donnees[3] = { 33, 2, 0 };
    VERIFIE(usb_ctrl_setup(set_mode, &d, &n) == CTRL_RECEPTION, "SET_REPORT: data expected");
    usb_ctrl_donnees(donnees, 3);
    VERIFIE(hid_mode() == HID_MODE_MULTIPOINT, "SET_REPORT 33 = 2 → multi-touch");
    uint8_t get_mode[8] = { 0xA1, 0x01, 33, 0x03, 0, 0, 3, 0 };
    VERIFIE(usb_ctrl_setup(get_mode, &d, &n) == CTRL_ENVOI && n == 3 && d[1] == 2, "GET_REPORT 33 reads the mode back");
    hid_regler_mode(HID_MODE_SOURIS);

    // Output SET_REPORT 0x51 on interface 2: rescue request through endpoint 0
    uint8_t set_sec[8] = { 0x21, 0x09, 0x51, 0x02, 2, 0, 64, 0 }, q[64] = { 0x51, 0xFB, 0x02 };
    VERIFIE(usb_ctrl_setup(set_sec, &d, &n) == CTRL_RECEPTION, "rescue request through endpoint 0");
    usb_ctrl_donnees(q, 64);
    VERIFIE(n_derniere_question == 64 && derniere_question[1] == 0xFB, "request passed on to the application");

    uint8_t inconnue[8] = { 0x40, 0x77, 0, 0, 0, 0, 0, 0 };
    VERIFIE(usb_ctrl_setup(inconnue, &d, &n) == CTRL_REFUS, "unknown vendor request refused");
}

// ---------- diagnostic report (51 FB 11) ----------
static void test_diag(void) {
    fl_diag d; memset(&d, 0, sizeof d);
    d.pret = 1; d.resultat = -3; d.etape = 2; d.adresse = 0x10; d.type = -1;
    d.max_x = 2559; d.max_y = 719; d.demarrages = 0x0102;
    for (int i = 0; i < 6; i++) d.identite[i] = (uint8_t)(0xE0 + i);
    d.id_sans_reponse = 4; d.deblocages = 2;
    d.niveaux_repos = 0x3; d.niveaux_apres_reset = 0xF; d.niveaux_maintenant = 0x7; d.balayages = 9;
    for (int i = 0; i < 16; i++) d.carte[i] = (uint8_t)(0x10 + i);
    d.interruptions = 0x1234; d.trames_lues = 0x2345; d.trames_avec_contacts = 0x3456; d.erreurs_bus = 0x4567;
    d.rapports_envoyes = 0x5678; d.rapports_abandonnes = 0x9A; d.usb_configure = 1; d.mode_hid = 2;
    for (int i = 0; i < 5; i++) d.trame[i] = (uint8_t)(0xA0 + i);
    uint8_t rep[64]; memset(rep, 0xEE, sizeof rep); rep[0] = 0x50; rep[1] = 0xA1; rep[2] = 0x11;
    diag_serialiser(&d, rep);
    VERIFIE(rep[0] == 0x50 && rep[1] == 0xA1 && rep[2] == 0x11, "header 50 A1 11 kept");
    VERIFIE(rep[3] == DIAG_VERSION && rep[4] == 1 && rep[5] == 0xFD && rep[6] == 2 && rep[7] == 0x10 && rep[8] == 0xFF, "state, signed code, step, address, sub-model");
    VERIFIE(rep[9] == 0xFF && rep[10] == 0x09 && rep[11] == 0xCF && rep[12] == 0x02 && rep[13] == 0x02 && rep[14] == 0x01, "resolution and boots in little-endian");
    VERIFIE(rep[15] == 0xE0 && rep[20] == 0xE5 && rep[21] == 4 && rep[22] == 2 && rep[23] == 0 && rep[26] == 0, "identity, read without reply, bus recoveries, reserved bytes at 0");
    VERIFIE(rep[27] == 0x3 && rep[28] == 0xF && rep[29] == 0x7 && rep[30] == 9 && rep[31] == 0x10 && rep[46] == 0x1F, "pin levels and bus map");
    VERIFIE(rep[47] == 0x34 && rep[48] == 0x12 && rep[49] == 0x45 && rep[51] == 0x56 && rep[53] == 0x67 && rep[55] == 0x78 && rep[56] == 0x56, "frame and report counters");
    VERIFIE(rep[57] == 0x9A && rep[58] == 0x82 && rep[59] == 0xA0 && rep[63] == 0xA4, "dropped reports, USB + mode, last frame");
    fl_diag_temps t; memset(&t, 0, sizeof t);
    t.active = 1; t.depuis_ms = 0x01020304; t.attente_10ms_us = 10000; t.reset_us = 200000; t.init_us = 0x11223344;
    t.balayage_us = 5; t.interruptions_usb = 0xA0B0C0D0; t.tours_boucle = 7; t.iter_par_us = 15;
    t.lecture_trame_us = 3100; t.i2c_demi_periode_us = 2;
    memset(rep, 0xEE, sizeof rep);
    diag_serialiser_temps(&t, rep);
    VERIFIE(rep[3] == 0x11 && rep[4] == 1 && rep[5] == 0x04 && rep[8] == 0x01, "page 1: header page × 16 + version, time in ms");
    VERIFIE(rep[9] == 0x10 && rep[10] == 0x27 && rep[13] == 0x40 && rep[14] == 0x0D && rep[15] == 0x03, "page 1: 10,000 µs and 200,000 µs");
    VERIFIE(rep[17] == 0x44 && rep[20] == 0x11 && rep[21] == 5 && rep[25] == 0xD0 && rep[28] == 0xA0 && rep[29] == 7 && rep[33] == 15,
            "page 1: durations, USB interrupts, loop iterations, iterations per µs");
    VERIFIE(rep[34] == 0x1C && rep[35] == 0x0C && rep[37] == 0 && rep[38] == 2, "page 1: time to read one frame, I²C half period");
    VERIFIE(diag_sature8(0xFF) == 0xFF && diag_sature8(7) == 8 && diag_sature16(0xFFFF) == 0xFFFF && diag_sature16(1) == 2, "saturating counters, never reset by overflow");
}

// ---------- simulated 0x2C controller (direct reads, no command) ----------
static int sim_adresse = 0x2C, sim_ecritures, sim_lectures, sim_lire_echoue;
static uint8_t sim_trame[75];

static int sim_sonder(uint8_t a) { return a == sim_adresse ? 0 : 1; }
static int sim_ecrire(uint8_t a, const uint8_t *d, int n) { (void)a; (void)d; (void)n; sim_ecritures++; return 1; }
static int sim_lire(uint8_t a, uint8_t *d, int n) {
    if (a != sim_adresse || sim_lire_echoue) return 1;
    sim_lectures++;
    memcpy(d, sim_trame, (size_t)n);
    return 0;
}
static void sim_attendre(uint32_t ms) { (void)ms; }
static const oth_bus SIM = { sim_sonder, sim_ecrire, sim_lire, sim_attendre };

// y16: Y as the controller gives it, already multiplied by 16 (a multiple of 16, up to 11504)
static void contact7(uint8_t *t, int i, int evt, int id, int x, int y16) {
    uint8_t *c = t + 5 + 7 * i;
    c[0] = (uint8_t)((evt << 6) | (id & 0x0F));
    c[1] = (uint8_t)(x & 0xFF);
    c[2] = (uint8_t)(((x >> 8) & 0x0F) | (y16 & 0xF0));
    c[3] = (uint8_t)(y16 >> 8);
}

static void test_oth(void) {
    // 7-byte contacts: down if bits 7–6 = 00, ID in bits 3–0, X and Y on 12 bits (Y × 16)
    uint8_t c7[70]; memset(c7, 0, sizeof c7);
    c7[0] = 0x05; c7[1] = 0x34; c7[2] = 0x52; c7[3] = 0x12;      // ID 5 down: X = 0x234, Y = 0x1250
    c7[7] = 0x81; c7[8] = 0xFF; c7[9] = 0xFF; c7[10] = 0xFF;      // ID 1, event 10: not down
    c7[14] = 0x02;                                                // ID 2 down, but beyond the announced count
    fl_contact d7[10];
    VERIFIE(oth_decoder_7(c7, 2, d7) == 10, "decoding 10 contacts of 7 bytes");
    VERIFIE(d7[0].pose && d7[0].id == 5 && d7[0].x == 0x234 && d7[0].y == 0x1250, "contact down: ID, X and Y");
    VERIFIE(!d7[1].pose && d7[1].id == 1 && d7[1].x == 0xFFF && d7[1].y == 0xFFF0, "contact not down (bits 7–6 ≠ 00), fields decoded");
    VERIFIE(!d7[2].pose, "contact beyond the announced count: never down");
    VERIFIE(hid_echelle(2559, 2559, 16383) == 16383 && hid_echelle(11504, 11504, 9599) == 9599 && hid_echelle(5752, 11504, 9599) == 4800,
            "scaling the 2559 × 11504 range to 16383 × 9599");

    // Start-up: scan, one 30-byte read, no write, fixed range
    oth_etat e; sim_adresse = 0x2C; sim_ecritures = sim_lectures = 0; sim_lire_echoue = 0;
    memset(sim_trame, 0, sizeof sim_trame); sim_trame[0] = 0xA5; sim_trame[1] = 0x10;
    VERIFIE(oth_init(&e, &SIM) == OTH_OK && e.adresse == 0x2C && e.type == 19 && e.max_x == 2559 && e.max_y == 11504,
            "start-up of the 0x2C controller, range 2559 × 11504");
    VERIFIE(sim_ecritures == 0 && sim_lectures == 1 && e.etape == OTH_ETAPE_PRET && e.identite[0] == 0xA5 && e.identite[1] == 0x10,
            "start-up: a single read, no command written, identity kept for diagnostics");
    sim_lire_echoue = 1;
    VERIFIE(oth_init(&e, &SIM) == OTH_OK && e.id_sans_reponse == 1, "start-up read without reply: counted, but not a failure (like the original)");
    sim_lire_echoue = 0;

    // Frames
    fl_contact b[10];
    memset(sim_trame, 0, sizeof sim_trame);
    sim_trame[4] = 2; contact7(sim_trame, 0, 0, 0, 2559, 11504); contact7(sim_trame, 1, 1, 3, 100, 32);
    int n = oth_trame(&e, &SIM, b);
    VERIFIE(n == 10 && b[0].pose && b[0].x == 2559 && b[0].y == 11504 && !b[1].pose && b[1].id == 3 && !b[2].pose,
            "frame with 2 announced contacts: one down, one lifted");
    VERIFIE(e.trame[0] == 2 && e.trame[1] == 0x00, "diagnostics: contact count and start of the 1st contact kept");
    memset(sim_trame, 0, sizeof sim_trame);
    for (int i = 0; i < 10; i++) contact7(sim_trame, i, 0, i, 200 * i, 960 * i);
    sim_trame[4] = 10;
    n = oth_trame(&e, &SIM, b);
    VERIFIE(n == 10 && b[9].pose && b[9].id == 9 && b[9].x == 1800 && b[9].y == 8640, "10 fingers in a single frame");
    sim_trame[4] = 11;
    VERIFIE(oth_trame(&e, &SIM, b) == 0, "more than 10 contacts announced → frame ignored, like the original");
    sim_lire_echoue = 1;
    VERIFIE(oth_trame(&e, &SIM, b) == OTH_ERR_BUS, "frame read without reply → bus error");
    sim_lire_echoue = 0;

    // Failures and full scan
    sim_adresse = 0x00; VERIFIE(oth_init(&e, &SIM) == OTH_ERR_AUCUN && e.etape == OTH_ETAPE_BALAYAGE, "empty bus → error, without hanging");
    sim_adresse = 0x10; VERIFIE(oth_init(&e, &SIM) == OTH_ERR_ADRESSE && e.adresse == 0x10, "other controller (0x10) → not supported");
    uint8_t carte[16];
    sim_adresse = 0x2C; VERIFIE(oth_balayer(&SIM, carte) == 1 && carte[5] == 0x10 && carte[0] == 0 && carte[15] == 0, "scan: 0x2C alone → bit 4 of byte 5");
    sim_adresse = 0x7F; VERIFIE(oth_balayer(&SIM, carte) == 1 && carte[15] == 0x80, "scan: 0x7F, the last address, included");
    sim_adresse = 0x01; VERIFIE(oth_balayer(&SIM, carte) == 0, "scan: 0x00 and 0x01 reserved, not probed");
}

int main(void) {
    test_secours();
    test_diag();
    test_essai();
    test_hid();
    test_descripteurs();
    test_ctrl();
    test_oth();
    printf("%d test(s), %d failure(s)\n", total, echecs);
    return echecs ? 1 : 0;
}
