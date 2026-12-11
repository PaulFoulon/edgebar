// SPDX-License-Identifier: GPL-3.0-or-later
// Offline tests of the EEPROM driver (materiel/eeprom.c) and of the switch to the bootloader (materiel/iap.c),
// against a SIMULATED flash controller that applies the protocol described in eeprom.c and reports every
// violation: operation without unlocking, erase or write without write enable, address outside the EEPROM, etc.
#include <stdio.h>
#include <string.h>
#include <setjmp.h>
#include <stdint.h>
#include "../src/materiel/eeprom.h"
#include "../src/materiel/iap.h"
#include "../src/materiel/garde.h"
#include "../src/materiel/systeme.h"

static int echecs, total;
#define VERIFIE(cond, ...) do { total++; if (!(cond)) { echecs++; printf("FAILED %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

// ---------- simulated controller ----------
#define BASE 0x70000u
static uint8_t memoire[0x8000];
static int acces;                 // 0 locked, 1 after 0x57, 2 unlocked
static uint8_t rom_cfg = 0x10;
static int trame;                 // transfer in progress
static uint8_t octets[300]; static int nb_octets, lectures;
static int debloque, occupe, operation_restante, toujours_occupe;
static int infractions;
static char derniere_infraction[120];
static uint32_t journal_op[64]; static int nb_op;   // (code << 24) | address, for each erase / write

static void infraction(const char *m) { infractions++; snprintf(derniere_infraction, sizeof derniere_infraction, "%s", m); }

static void executer(void) {
    if (nb_octets == 0) return;
    uint8_t op = octets[0];
    uint32_t a = nb_octets >= 4 ? ((uint32_t)octets[1] << 16 | (uint32_t)octets[2] << 8 | octets[3]) : 0;
    if (op == 0x06) { debloque = 1; return; }
    if (op == 0x81 || op == 0x02) {
        if ((rom_cfg & 0xE0) != 0xE0) { infraction("write without unlocking the controller"); return; }
        if (!debloque) { infraction("erase or write without 06"); return; }
        debloque = 0;
        if (nb_op < 64) journal_op[nb_op++] = ((uint32_t)op << 24) | a;
        if (a < BASE || a >= BASE + sizeof memoire) { infraction("address outside the EEPROM"); return; }
        if (op == 0x81) {
            if (a & 0xFF) { infraction("unaligned erase"); return; }
            memset(memoire + (a - BASE), 0xFF, 256);
        } else {
            int n = nb_octets - 4;
            if ((a & 0xFF) + (uint32_t)n > 256) { infraction("write across two pages"); return; }
            for (int i = 0; i < n; i++) memoire[a - BASE + (uint32_t)i] &= octets[4 + i];   // flash: 1 → 0 only
        }
        operation_restante = 3;   // the status stays "busy" for 3 reads
    }
}

uint8_t sim_lire(uint32_t adr) {
    if (adr == 0x40001044u) return rom_cfg;
    if (adr == 0x40001806u) { if (toujours_occupe) return 0x80; uint8_t v = occupe ? 0x80 : 0; occupe = 0; return v; }
    if (adr == 0x40001804u) {
        if (!trame) { infraction("read outside a transfer"); return 0; }
        int k = lectures++;
        if (octets[0] == 0x05) {                                   // status: one dummy byte, then the status
            if (k == 0) return 0x00;
            uint8_t e = operation_restante > 0 ? 1 : 0;
            if (operation_restante > 0) operation_restante--;
            return e;
        }
        if (octets[0] == 0x0B) {                                   // read: code, 3 address bytes, 2 dummy bytes
            if (nb_octets != 6) { infraction("read without address and dummy bytes"); return 0; }
            uint32_t a = (uint32_t)octets[1] << 16 | (uint32_t)octets[2] << 8 | octets[3];
            return memoire[a - BASE + (uint32_t)k];
        }
        infraction("unexpected read");
        return 0;
    }
    infraction("read of an unknown register");
    return 0;
}

void sim_ecrire(uint32_t adr, uint8_t v) {
    if (adr == 0x40001040u) { acces = v == 0x57 ? 1 : (v == 0xA8 && acces == 1) ? 2 : 0; return; }
    if (adr == 0x40001044u) { if (acces != 2) infraction("ROM_CFG changed without protected access"); rom_cfg = v; return; }
    if (adr == 0x40001806u) {
        if (v == 0x05) { trame = 1; nb_octets = 0; lectures = 0; }
        else if (v == 0x00) { if (trame) executer(); trame = 0; }
        else if (v == 0x04) { trame = 0; }
        else infraction("unknown control value");
        return;
    }
    if (adr == 0x40001804u) {
        if (!trame) { infraction("write outside a transfer"); return; }
        if (nb_octets < (int)sizeof octets) octets[nb_octets++] = v;
        occupe = 1;
        return;
    }
    infraction("write to an unknown register");
}

// ---------- functions of systeme.c replaced for the Mac ----------
static jmp_buf redemarrage; static int redemarrages;
void attendre_us(uint32_t us) { (void)us; }
static int irq_coupees;
irq_etat irq_tout_couper(void) { irq_coupees++; irq_etat e = { 0, 0 }; return e; }
void irq_tout_retablir(irq_etat e) { (void)e; irq_coupees--; }
void remise_a_zero(void) { redemarrages++; longjmp(redemarrage, 1); }

static void remplir_au_hasard(void) { for (size_t i = 0; i < sizeof memoire; i++) memoire[i] = (uint8_t)(i * 37 + 11); }

int main(void) {
    static const uint8_t marqueur[16] = { 0xFB, 1, 0xFB, 2, 0xFB, 3, 0xFB, 4, 0xFB, 5, 0xFB, 6, 0xFB, 7, 0xFB, 8 };

    remplir_au_hasard();
    VERIFIE(eeprom_effacer_256(0) == EEPROM_OK, "erase of sector 0");
    int tout_ff = 1; for (int i = 0; i < 256; i++) if (memoire[i] != 0xFF) tout_ff = 0;
    VERIFIE(tout_ff && memoire[256] == (uint8_t)(256 * 37 + 11), "256 bytes erased, not one more");
    VERIFIE(rom_cfg == 0x10 && acces == 0, "controller locked again (code offset bit kept)");

    VERIFIE(eeprom_ecrire(0, marqueur, 16) == EEPROM_OK, "marker written, read back and checked");
    VERIFIE(memcmp(memoire, marqueur, 16) == 0 && memoire[16] == 0xFF, "marker in place, nothing else");

    remplir_au_hasard();
    VERIFIE(eeprom_ecrire(0, marqueur, 16) == EEPROM_ERR_VERIF, "write over an area not erased: the read-back detects it");

    VERIFIE(eeprom_effacer_256(0x10) == EEPROM_ERR_ARG, "unaligned erase refused");
    VERIFIE(eeprom_effacer_256(0x8000) == EEPROM_ERR_ARG, "erase outside the EEPROM refused");
    VERIFIE(eeprom_ecrire(0xF8, marqueur, 16) == EEPROM_ERR_ARG, "write across two pages refused");
    VERIFIE(eeprom_ecrire(0, marqueur, 0) == EEPROM_ERR_ARG, "empty write refused");

    toujours_occupe = 1;
    VERIFIE(eeprom_effacer_256(0) == EEPROM_ERR_DELAI, "controller stuck: timeout, no hang");
    VERIFIE(rom_cfg == 0x10, "controller locked again even after a timeout");
    toujours_occupe = 0;

    VERIFIE(infractions == 0, "no protocol violation (last one: %s)", derniere_infraction);

    // Full switch to the bootloader: marker written, then restart
    remplir_au_hasard(); redemarrages = 0;
    if (!setjmp(redemarrage)) { iap_entrer(); VERIFIE(0, "iap_entrer should have restarted"); }
    VERIFIE(redemarrages == 1 && memcmp(memoire, marqueur, 16) == 0, "iap_entrer: marker FB 01 … FB 08 at the start of the EEPROM, then restart");

    // Write failure: no restart, the firmware carries on
    toujours_occupe = 1; redemarrages = 0;
    if (!setjmp(redemarrage)) { int r = iap_entrer(); VERIFIE(r < 0 && redemarrages == 0, "failure: iap_entrer returns without restarting"); }
    else VERIFIE(0, "iap_entrer restarted despite a failure");
    toujours_occupe = 0;

    // Read
    remplir_au_hasard();
    uint8_t lu[8];
    VERIFIE(eeprom_lire(0x200, lu, 8) == EEPROM_OK && memcmp(lu, memoire + 0x200, 8) == 0, "read through the controller");
    VERIFIE(eeprom_lire(0xFC, lu, 8) == EEPROM_ERR_ARG, "read across two pages refused");

    // The switch to the bootloader also resets the boot counter of trial images
    remplir_au_hasard();
    if (!setjmp(redemarrage)) iap_entrer();
    VERIFIE(memoire[0x100] == 0xFF && memoire[0x1FF] == 0xFF, "iap_entrer: boot counter erased");

    // Found in code review: writing the marker is the last operation on the EEPROM
    remplir_au_hasard(); nb_op = 0;
    if (!setjmp(redemarrage)) iap_entrer();
    VERIFIE(nb_op == 3 && journal_op[0] == (0x81u << 24 | 0x70100) && journal_op[1] == (0x81u << 24 | 0x70000) && journal_op[2] == (0x02u << 24 | 0x70000),
            "iap_entrer: counter erased, then marker erased and written; nothing after (%d operations)", nb_op);
    toujours_occupe = 1; irq_coupees = 0;
    if (!setjmp(redemarrage)) iap_entrer();
    VERIFIE(irq_coupees == 0, "failure: interrupts restored before returning");
    toujours_occupe = 0;

    // Guard of trial images: "thermometer" counter, back to the bootloader on the 4th boot without confirmation
    memset(memoire, 0xFF, sizeof memoire); redemarrages = 0;
    int redemarre = 0;
    for (int demarrage = 1; demarrage <= 3; demarrage++) {
        if (!setjmp(redemarrage)) garde_demarrage(3); else redemarre = 1;
    }
    VERIFIE(!redemarre && memoire[0x100] == 0x1F, "3 unconfirmed boots counted (0xFF → 0x7F → 0x3F → 0x1F), without restart");
    if (!setjmp(redemarrage)) { garde_demarrage(3); VERIFIE(0, "the 4th boot should have handed over"); }
    VERIFIE(redemarrages == 1 && memcmp(memoire, marqueur, 16) == 0 && memoire[0x100] == 0xFF, "4th boot: marker set, counter reset, restart into the bootloader");

    memset(memoire, 0xFF, sizeof memoire);
    if (!setjmp(redemarrage)) garde_demarrage(3);
    if (!setjmp(redemarrage)) garde_demarrage(3);
    garde_valider();
    VERIFIE(memoire[0x100] == 0xFF, "confirmation: counter reset");

    memset(memoire, 0xFF, sizeof memoire); memoire[0x100] = 0xAA; redemarrages = 0;
    if (!setjmp(redemarrage)) garde_demarrage(3);
    VERIFIE(redemarrages == 1, "unreadable counter (0xAA): back to the bootloader to be safe");

    VERIFIE(infractions == 0, "no protocol violation overall (last one: %s)", derniere_infraction);
    printf("%d test(s) EEPROM, %d failure(s)\n", total, echecs);
    return echecs ? 1 : 0;
}
