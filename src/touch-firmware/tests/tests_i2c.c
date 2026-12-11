// SPDX-License-Identifier: GPL-3.0-or-later
// Offline tests of the software I²C (materiel/i2c_logiciel.c) connected to the "OTH" driver (logique/oth.c), against
// SIMULATED PA12 (SDA) / PA13 (SCL) pins and a touch controller simulated AT THE BIT LEVEL.
//
// At each wait of the driver (pause between two edges), the simulator computes the level of the lines (open-drain
// bus: a line is low if anyone pulls it low), makes the slave controller react (START, STOP, bits,
// acknowledgements, bytes read) and updates the pin input register. It reports every anomaly:
// electrical conflict (the master drives a 1 while the slave pulls to 0), SDA changing while SCL is high
// outside START/STOP, bus not released at the end.
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>

static uint8_t reg_sys[0x200], reg_pfic[0x1000];
// R32_PA_CLR acts on every write in the hardware: each write gets its own slot, and all of them are
// applied at the next sampling (the driver never writes 0 then 1 to the same pin between two pauses).
static uint32_t cases_clr[64]; static int nb_clr;
static volatile void *sim_reg(uint32_t a) {
    if (a == 0x400010ACu) { if (nb_clr >= 64) { printf("too many CLR writes between two pauses\n"); exit(3); } return &cases_clr[nb_clr++]; }
    if (a >= 0x40001000u && a < 0x40001200u) return &reg_sys[a - 0x40001000u];
    if (a >= 0xE000E000u && a < 0xE000F000u) return &reg_pfic[a - 0xE000E000u];
    printf("ACCESS TO A REGISTER THAT IS NOT SIMULATED: 0x%08x\n", a); exit(3);
}
#include "../src/materiel/ch57x.h"
#undef R8
#undef R16
#undef R32
#define R8(a)   (*(volatile uint8_t  *)sim_reg(a))
#define R16(a)  (*(volatile uint16_t *)sim_reg(a))
#define R32(a)  (*(volatile uint32_t *)sim_reg(a))

static void echantillonner(void);
void attendre_us(uint32_t us) { (void)us; echantillonner(); }
void attendre_ms(uint32_t ms) { (void)ms; }
void irq_activer(int n) { (void)n; }
void irq_desactiver(int n) { (void)n; }

#include "../src/materiel/i2c_logiciel.c"
#include "../src/logique/oth.h"

static int echecs, total;
#define VERIFIE(cond, ...) do { total++; if (!(cond)) { echecs++; printf("FAILED %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

#define SDA_B FL_BROCHE_SDA
#define SCL_B FL_BROCHE_SCL

// ---------- slave touch controller ----------
static uint8_t adresse_esclave = 0x2C;
static uint8_t esclave_tire_sda;                // 1: the slave pulls SDA to 0
static int infractions;
static void infraction(const char *m) { if (infractions++ < 10) printf("  I²C violation: %s\n", m); }

enum { REPOS, ADRESSE, ECRITURE, LECTURE, IGNORE };
static int etat = REPOS, nbits, ack_a_envoyer, octet_en_cours, attend_ack_maitre;
static uint8_t octet;
static uint8_t commande[8]; static int ncommande;
static uint8_t reponse[160]; static int nreponse, preponse;
static int nb_start, nb_stop, nb_lectures_trame;
static uint8_t trame_yt[75];                    // 0x2C controller: every read returns this frame, without a command

static void preparer_reponse(void) {
    memcpy(reponse, trame_yt, 75); nreponse = 75; nb_lectures_trame++;
    preponse = 0;
    ncommande = 0;
}

static void sur_front_montant(int sda) {
    if (ack_a_envoyer) return;                  // 9th clock: the slave acknowledges
    if (etat == ADRESSE || etat == ECRITURE) {
        if (nbits < 8) { octet = (uint8_t)((octet << 1) | sda); nbits++; }
    } else if (etat == LECTURE && attend_ack_maitre) {
        attend_ack_maitre = 0;
        if (sda) etat = IGNORE;                    // NACK from the master: end of the read
        else octet_en_cours = 1;                   // ACK: next byte
    }
}

static void sur_front_descendant(void) {
    if (ack_a_envoyer) { esclave_tire_sda = 0; ack_a_envoyer = 0;
        if (etat == LECTURE) { octet = preponse < nreponse ? reponse[preponse++] : 0xFF; nbits = 0; esclave_tire_sda = !(octet & 0x80); nbits = 1; }
        return; }
    if ((etat == ADRESSE || etat == ECRITURE) && nbits == 8) {
        if (etat == ADRESSE) {
            if ((octet >> 1) == adresse_esclave) {
                esclave_tire_sda = 1; ack_a_envoyer = 1;
                if (octet & 1) { etat = LECTURE; preparer_reponse(); }
                else { etat = ECRITURE; ncommande = 0; }
            } else etat = IGNORE;
        } else {
            if (ncommande < 8) commande[ncommande++] = octet;
            esclave_tire_sda = 1; ack_a_envoyer = 1;
        }
        nbits = 0; octet = 0;
        return;
    }
    if (etat == LECTURE) {
        if (octet_en_cours) {                     // after the master's ACK: a new byte
            octet_en_cours = 0;
            octet = preponse < nreponse ? reponse[preponse++] : 0xFF;
            nbits = 0;
        }
        if (nbits < 8) { esclave_tire_sda = !(octet & (0x80 >> nbits)); nbits++; }
        else { esclave_tire_sda = 0; attend_ack_maitre = 1; }   // 9th clock: the master acknowledges
    }
}

// ---------- lines ----------
static int scl_avant = 1, sda_avant = 1;
static void echantillonner(void) {
    // Clear register: applied as the hardware would
    uint32_t clr = 0; for (int i = 0; i < nb_clr; i++) { clr |= cases_clr[i]; cases_clr[i] = 0; } nb_clr = 0;
    R32_PA_OUT = R32_PA_OUT & ~clr;
    uint32_t dir = R32_PA_DIR, out = R32_PA_OUT;
    int maitre_scl = (dir & SCL_B) ? ((out & SCL_B) ? 1 : 0) : -1;   // -1: released
    int maitre_sda = (dir & SDA_B) ? ((out & SDA_B) ? 1 : 0) : -1;
    int scl = maitre_scl == 0 ? 0 : 1;
    if (maitre_sda == 1 && esclave_tire_sda) infraction("conflict: the master drives SDA to 1 while the slave pulls it to 0");
    int sda = (maitre_sda == 0 || esclave_tire_sda) ? 0 : 1;

    if (scl && scl_avant && sda != sda_avant) {
        if (!sda) { etat = ADRESSE; nbits = 0; octet = 0; esclave_tire_sda = 0; ack_a_envoyer = 0; attend_ack_maitre = 0; octet_en_cours = 0; nb_start++; }
        else { if (etat == ECRITURE) { /* command complete */ } etat = REPOS; esclave_tire_sda = 0; nb_stop++; }
    } else if (scl && !scl_avant) sur_front_montant(sda);
    else if (!scl && scl_avant) { sur_front_descendant(); sda = (maitre_sda == 0 || esclave_tire_sda) ? 0 : 1; }

    R32_PA_PIN = (R32_PA_PIN & ~(SDA_B | SCL_B)) | (sda ? SDA_B : 0) | (scl ? SCL_B : 0);
    scl_avant = scl; sda_avant = sda;
}


int main(void) {
    // Controller reset: PA14 ends as an output at 1, PA15 as a floating input
    controleur_reinitialiser();
    VERIFIE((R32_PA_DIR & FL_BROCHE_RST) && (R32_PA_OUT & FL_BROCHE_RST), "reset: PA14 (reset) as an output, released at 1");
    VERIFIE(!(R32_PA_DIR & FL_BROCHE_INT) && !(R32_PA_PU & FL_BROCHE_INT), "reset: PA15 handed back to the controller (floating input)");
    VERIFIE(!(R32_PA_DIR & (SDA_B | SCL_B)), "reset: SDA and SCL untouched");
    i2c_demarrer();
    R32_PA_PIN = SDA_B | SCL_B;

    // The Edge's controller (0x2C, BOE_YT7875): direct 75-byte read, 7-byte contacts from byte 5
    oth_etat e; fl_contact b[10]; int r, n;
    memset(trame_yt, 0, sizeof trame_yt);
    trame_yt[4] = 2;                                                        // two contacts announced
    trame_yt[5] = 0x00; trame_yt[6] = 0xFF; trame_yt[7] = 0xF9; trame_yt[8] = 0x2C;   // ID 0 down, X 2559, Y 719 × 16
    trame_yt[12] = 0x43; trame_yt[13] = 100; trame_yt[14] = 0x30; trame_yt[15] = 0x01; // ID 3 lifted (bits 7–6 = 01)
    r = oth_init(&e, &bus_materiel);
    VERIFIE(r == OTH_OK && e.adresse == 0x2C && e.type == 19 && e.max_x == 2559 && e.max_y == 11504,
            "bit-level scan: 0x02 to 0x2B without reply, 0x2C found, range 2559 × 11504 (code %d)", r);
    VERIFIE(ncommande == 0 && nb_lectures_trame == 1, "start-up: a single read, no command written");
    n = oth_trame(&e, &bus_materiel, b);
    VERIFIE(n == 10 && b[0].pose && b[0].id == 0 && b[0].x == 2559 && b[0].y == 11504 && !b[1].pose && b[1].id == 3 && b[1].x == 100,
            "75-byte frame read bit by bit: finger down decoded, lifted finger recognized");
    VERIFIE(e.trame[0] == 2 && e.trame[1] == 0x00 && e.trame[4] == 0x2C, "diagnostics: contact count and 1st contact kept");
    VERIFIE(nb_start == nb_stop, "every START has its STOP (%d)", nb_start);
    VERIFIE((R32_PA_DIR & (SDA_B | SCL_B)) == 0, "bus released at the end (SDA and SCL as inputs)");

    // Controller missing: full scan without hanging
    adresse_esclave = 0x7F + 1;   // nobody answers
    VERIFIE(oth_init(&e, &bus_materiel) == OTH_ERR_AUCUN, "no controller: clean error, without hanging");

    // Full diagnostic scan, bit by bit: only the controller's address acknowledges
    adresse_esclave = 0x2C;
    uint8_t carte[16];
    VERIFIE(oth_balayer(&bus_materiel, carte) == 1 && carte[5] == 0x10, "full scan over the software I²C: 0x2C alone");
    VERIFIE((R32_PA_DIR & (SDA_B | SCL_B)) == 0, "bus released after the full scan");

    // Bus recovery: free → nothing to do; slave interrupted in the middle of a byte, SDA held at 0 → clocks + STOP
    VERIFIE(i2c_debloquer() == 0, "recovery: bus free, nothing to do");
    int stops = nb_stop;
    etat = LECTURE; octet = 0x00; nbits = 1; esclave_tire_sda = 1; ack_a_envoyer = 0; attend_ack_maitre = 0; octet_en_cours = 0;
    preponse = nreponse = 0;
    sda_avant = 0;                              // injected state: SDA already low (otherwise the simulator would see a START)
    echantillonner();
    VERIFIE((R32_PA_PIN & SDA_B) == 0, "recovery: SDA held at 0 by the slave before the operation");
    r = i2c_debloquer();
    VERIFIE(r > 0 && r <= 9, "recovery: SDA released after %d clock(s)", r);
    VERIFIE(nb_stop == stops + 1 && etat == REPOS && !esclave_tire_sda, "recovery: STOP sent, slave back to idle");
    VERIFIE((R32_PA_DIR & (SDA_B | SCL_B)) == 0, "recovery: bus released");
    e.adresse = 0x2C;                           // the last oth_init was the "no controller" case
    n = oth_trame(&e, &bus_materiel, b);
    VERIFIE(n == 10 && b[0].pose && b[0].x == 2559, "recovery: normal frame read afterwards (%d)", n);

    VERIFIE(infractions == 0, "no electrical or I²C protocol violation");
    printf("%d test(s) I²C, %d failure(s)\n", total, echecs);
    return echecs ? 1 : 0;
}
