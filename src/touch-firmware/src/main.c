// SPDX-License-Identifier: GPL-3.0-or-later
// Open-source firmware for the XENEON EDGE touch panel.
//
// Startup order, chosen so that the touch panel ALWAYS stays rewritable over USB:
//   1. clock, then USB and the rescue interface (51 FB 01), driven entirely by the USB interrupt;
//   2. only then, the touch controller. If it does not answer, it is retried every 2 s; USB stays active.
// No watchdog by default: a restart loop would prevent the host from enumerating the touch panel,
// and so from sending 51 FB 01. If the main loop gets stuck, the USB interrupt still answers.
//
// TRIAL images (build.sh trial targets): FL_ESSAI_SECONDES sets a delay after which, without a confirmation
// from the host (51 FB 10), the touch panel goes back to its bootloader by itself (logique/essai.c, materiel/minuterie.c).
// FL_SANS_TACTILE: the image does not start touch (trial of the clock and USB alone).
#include "config.h"
#include "logique/secours.h"
#include "logique/hid.h"
#include "logique/oth.h"
#include "logique/usb_ctrl.h"
#include "logique/essai.h"
#include "logique/diag.h"
#include "materiel/ch57x.h"
#include "materiel/systeme.h"
#include "materiel/i2c_logiciel.h"
#include "materiel/usb_ch57x.h"
#include "materiel/iap.h"
#include "materiel/minuterie.h"
#include "materiel/garde.h"

static uint8_t reponse_secours[64];
static volatile fl_diag diag;      // diagnostic report (51 FB 11), filled by the main loop
static volatile fl_diag_temps diag_temps;   // page 1 of the report: timings
static volatile uint32_t tours_boucle;

// Called from the USB interrupt (endpoint 2 OUT, or SET_REPORT on endpoint 0).
void fl_question_secours(const uint8_t *d, int n) {
    int nrep;
    secours_action a = secours_traiter(d, n, reponse_secours, &nrep);
    if (a == SECOURS_DIAG && n > 3 && d[3] == 1) {
        diag_temps.depuis_ms = minuterie_100us() / 10u;
        diag_temps.interruptions_usb = usb_interruptions;
        diag_temps.tours_boucle = tours_boucle;
        diag_temps.iter_par_us = FL_ITER_PAR_US;
        diag_temps.i2c_demi_periode_us = FL_I2C_DEMI_PERIODE_US;
        diag_serialiser_temps(&diag_temps, reponse_secours);
    } else if (a == SECOURS_DIAG) {
        diag.niveaux_maintenant = broches_niveaux();
        diag.interruptions = trame_interruptions;
        diag.usb_configure = (uint8_t)usb_pret();
        diag.mode_hid = hid_mode();
        diag_serialiser(&diag, reponse_secours);
    }
    usb_envoyer(USB_EP_SECOURS, reponse_secours, nrep);
#if defined(FL_ESSAI_SECONDES)
    if (a == SECOURS_VALIDER) { essai_valider(); garde_valider(); }   // not applicable in the final image
#endif
    if (a == SECOURS_ENTRER_IAP) {
        // The 50 A1 02 response is NOT sent: as long as the USB interrupt is not acknowledged (RB_UC_INT_BUSY), the
        // controller answers NAK to everything, and iap_entrer restarts the chip first. The original firmware does the
        // same; the flashing tools expect it ("no response to 51 FB 01") and wait for the bootloader. Left as is: the
        // rescue stays entirely in the interrupt, even if the main loop is stuck.
        attendre_us(5000);
        iap_entrer();        // only returns on failure: the touch panel then stays on this firmware
    }
}

__attribute__((interrupt("machine"))) HIGHCODE void interruption_inconnue(void) {
    // Unexpected exception or interrupt: restart cleanly rather than stay frozen.
    remise_a_zero();
}

static oth_etat tactile;
static int tactile_pret;
static uint8_t mode_envoye = HID_MODE_SOURIS;
static uint16_t temps_balayage;   // "Scan Time" of the multi-touch reports, in 100 µs (timer, truncated to 16 bits)

static void demarrer_tactile(void) {
    uint32_t t0 = minuterie_us();   // check of the waits: 10 ms requested, actual duration recorded
    attendre_ms(10);
    uint32_t t1 = minuterie_us();
    diag_temps.attente_10ms_us = t1 - t0;
    diag_temps.active = t1 != 0;

    i2c_demarrer();
    if (i2c_debloquer() != 0) diag.deblocages = diag_sature8(diag.deblocages);
    diag.niveaux_repos = broches_niveaux();
    controleur_reinitialiser();     // the original firmware does it before each start of the controller
    uint32_t t2 = minuterie_us();
    diag_temps.reset_us = t2 - t1;
    diag.niveaux_apres_reset = broches_niveaux();
    int r = oth_init(&tactile, &bus_materiel);
    uint32_t t3 = minuterie_us();
    diag_temps.init_us = t3 - t2;
    tactile_pret = r == OTH_OK;

    diag.demarrages = diag_sature16(diag.demarrages);
    diag.resultat = (int8_t)r;
    diag.etape = tactile.etape;
    diag.adresse = tactile.adresse;
    diag.type = tactile.type;
    diag.max_x = tactile.max_x;
    diag.max_y = tactile.max_y;
    for (int i = 0; i < 6; i++) diag.identite[i] = tactile.identite[i];
    diag.id_sans_reponse = tactile.id_sans_reponse;

    if (tactile_pret) {
        trame_signal_configurer();
    } else {
        uint8_t carte[16];          // failed start: which addresses really answer? (≈ 15 ms)
        oth_balayer(&bus_materiel, carte);
        diag_temps.balayage_us = minuterie_us() - t3;
        for (int i = 0; i < 16; i++) diag.carte[i] = carte[i];
        diag.balayages = diag_sature8(diag.balayages);
        controleur_relacher();
    }
    diag.pret = (uint8_t)tactile_pret;
}

static uint8_t souris_a_relacher;  // mode change: mouse release not sent yet

// Sends the k contacts in the report of the current mode, and confirms the send to the finger tracking (hid.c).
// Returns 1 if the report was sent, 0 if it was dropped (USB endpoint busy), -1 if there was nothing to send.
static int envoyer_contacts(const fl_contact *c, int k) {
    uint8_t r[FL_TAILLE_MULTIPOINT];
    uint8_t mode = hid_mode();
    if (mode != mode_envoye) { souris_a_relacher = 1; mode_envoye = mode; }
    if (souris_a_relacher) {                          // release the mouse, until it is sent
        fl_contact aucun = { 0, 0, 0, 0 };
        hid_rapport_souris(&aucun, 1, r);
        if (usb_envoyer(USB_EP_SOURIS, r, FL_TAILLE_SOURIS)) souris_a_relacher = 0;
    }
    // Nothing put down or lifted: no report. Essential if PA15 stays at 0 and frames are read continuously:
    // in mouse mode, repeated empty reports would keep bringing the Mac's pointer back to the last point touched.
    if (k == 0) return -1;
    int envoye;
    if (mode == HID_MODE_MULTIPOINT) {
        hid_rapport_multipoint(c, k, temps_balayage, r);
        envoye = usb_envoyer(USB_EP_TACTILE, r, FL_TAILLE_MULTIPOINT);
    } else {
        hid_rapport_souris(c, k, r);
        envoye = usb_envoyer(USB_EP_SOURIS, r, FL_TAILLE_SOURIS);
    }
    hid_confirmer_envoi(envoye);
    return envoye;
}

static void envoyer_trame(const fl_contact *bruts, int n) {
    fl_contact c[FL_MAX_DOIGTS];
    int k = hid_suivre(bruts, n, tactile.max_x, tactile.max_y, c);
    int envoye = envoyer_contacts(c, k);
    if (envoye == 1) diag.rapports_envoyes = diag_sature16(diag.rapports_envoyes);
    if (envoye == 0) diag.rapports_abandonnes = diag_sature8(diag.rapports_abandonnes);
}

// Without a new frame (the controller goes quiet when nothing touches the screen anymore): resend what was not sent.
static void relancer_envois(void) {
    if (!usb_pret() || !(souris_a_relacher || hid_leves_en_attente())) return;
    fl_contact c[FL_MAX_DOIGTS];
    if (envoyer_contacts(c, hid_relancer_leves(c)) == 1) diag.rapports_envoyes = diag_sature16(diag.rapports_envoyes);
}

#ifndef FL_ESSAI_DEMARRAGES_MAX
#define FL_ESSAI_DEMARRAGES_MAX 3
#endif

int main(void) {
#if defined(FL_ESSAI_SECONDES)
    garde_demarrage(FL_ESSAI_DEMARRAGES_MAX);   // too many boots without confirmation: back to the bootloader, right away
#endif
    horloge_pll_60mhz();
#if defined(FL_ESSAI_SECONDES)
    essai_demarrer(FL_ESSAI_SECONDES * MINUTERIE_TICS_PAR_SECONDE);   // 0. automatic return, before anything else
#endif
    minuterie_demarrer();           // clock; in the trial images, also the automatic return
    usb_demarrer();                 // 1. the rescue path
    attendre_ms(100);
#if defined(FL_SANS_TACTILE)
    for (;;) { }                    // USB-only trial: everything happens in the interrupts
#else
    demarrer_tactile();             // 2. then touch
#endif

    uint32_t attente_reprise = 0;
    for (;;) {
        tours_boucle = tours_boucle + 1;
        if (!tactile_pret) {
            attendre_ms(10);
            if (++attente_reprise >= 200) { attente_reprise = 0; demarrer_tactile(); }
            continue;
        }
        if (trame_prete || trame_signal_actif()) {
            trame_prete = 0;
            fl_contact bruts[FL_MAX_DOIGTS];
            uint32_t t = minuterie_us();
            temps_balayage = (uint16_t)minuterie_100us();   // time of the frame, in 100 µs (16 bits, no jump)
            int n = oth_trame(&tactile, &bus_materiel, bruts);
            diag_temps.lecture_trame_us = minuterie_us() - t;
            diag.trames_lues = diag_sature16(diag.trames_lues);
            for (int i = 0; i < 5; i++) diag.trame[i] = tactile.trame[i];
            if (n > 0) diag.trames_avec_contacts = diag_sature16(diag.trames_avec_contacts);
            if (n > 0 && usb_pret()) envoyer_trame(bruts, n);
            if (n < 0) {                    // bus error: restart the controller in 2 s
                diag.erreurs_bus = diag_sature16(diag.erreurs_bus);
                tactile_pret = 0;
                diag.pret = 0;
            }
            irq_activer(IRQ_GPIO_A);
        } else {
            relancer_envois();
        }
    }
}
