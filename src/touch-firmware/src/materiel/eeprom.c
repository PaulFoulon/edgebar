// SPDX-License-Identifier: GPL-3.0-or-later
// Driver for the CH57x EEPROM ("Data-Flash"), written from scratch.
//
// The internal flash controller is driven like a serial memory: open a frame, send an operation code, a 3-byte
// address (most significant byte first), then data; a busy bit signals the end of each byte. Sources of this
// description:
//   - register names and addresses: CH573SFR.h (WCH evaluation kit): R8_GLOB_ROM_CFG 0x40001044
//     (bits RB_ROM_CTRL_EN 0x20, RB_ROM_DATA_WE 0x40, RB_ROM_CODE_WE 0x80), R8_FLASH_DATA 0x40001804,
//     R8_FLASH_CTRL 0x40001806, DATA_FLASH_ADDR 0x70000;
//   - frame sequence and operation codes: the open-source project ch32-rs/flash-algorithms (MIT or Apache-2.0),
//     whose "usr-data" algorithm was validated on the CH573 (erase, write and read back of 256 bytes).
// No code from WCH or ch32-rs is reused here: only the protocol.
//
// Every function that touches the controller runs from RAM (HIGHCODE): during a frame, the processor cannot fetch
// instructions from the flash. The caller must disable interrupts.
#include "eeprom.h"
#include "systeme.h"

#if defined(FL_TEST_HOTE)
// Tests on the Mac: register accesses go to a simulated controller (tests/tests_eeprom.c).
uint8_t sim_lire(uint32_t adresse);
void    sim_ecrire(uint32_t adresse, uint8_t v);
#define LIRE(a)        sim_lire(a)
#define ECRIRE(a, v)   sim_ecrire(a, (uint8_t)(v))
#else
#define LIRE(a)        (*(volatile uint8_t *)(a))
#define ECRIRE(a, v)   (*(volatile uint8_t *)(a) = (uint8_t)(v))
#endif

#define ACCES_PROTEGE   0x40001040u   // R8_SAFE_ACCESS_SIG
#define ROM_CFG         0x40001044u   // R8_GLOB_ROM_CFG
#define FLASH_DATA      0x40001804u   // R8_FLASH_DATA
#define FLASH_CTRL      0x40001806u   // R8_FLASH_CTRL

#define ROM_ACCES       0xE0u         // RB_ROM_CTRL_EN | RB_ROM_DATA_WE | RB_ROM_CODE_WE
#define ROM_GARDER      0x10u         // RB_ROM_CODE_OFS: the only bit kept when closing
#define CTRL_OCCUPE     0x80u
#define CTRL_REPOS      0x00u
#define CTRL_TRAME      0x05u
#define CTRL_RAZ        0x04u

#define OP_DEBLOQUER    0x06u         // sent on its own before each erase or write
#define OP_EFFACER_256  0x81u
#define OP_ECRIRE       0x02u
#define OP_LIRE         0x0Bu
#define OP_ETAT         0x05u
#define OP_REVEIL       0xFFu

#define BASE_EEPROM     0x70000u      // DATA_FLASH_ADDR
#define TAILLE_EEPROM   0x8000u
#define ATTENTE_MAX     0x80000u

HIGHCODE static int attendre_libre(void) {
    for (uint32_t i = 0; i < ATTENTE_MAX; i++) if (!(LIRE(FLASH_CTRL) & CTRL_OCCUPE)) return 0;
    return EEPROM_ERR_DELAI;
}

HIGHCODE static void debut(uint8_t op) {
    ECRIRE(FLASH_CTRL, CTRL_REPOS);
    ECRIRE(FLASH_CTRL, CTRL_TRAME);
#if defined(__riscv)
    __asm__ volatile("nop; nop");
#endif
    ECRIRE(FLASH_DATA, op);
}

HIGHCODE static int envoyer(uint8_t v) {
    if (attendre_libre()) return EEPROM_ERR_DELAI;
    ECRIRE(FLASH_DATA, v);
    return 0;
}

HIGHCODE static int recevoir(uint8_t *v) {
    if (attendre_libre()) return EEPROM_ERR_DELAI;
    *v = LIRE(FLASH_DATA);
    return 0;
}

HIGHCODE static int fin(void) {
    int r = attendre_libre();
    ECRIRE(FLASH_CTRL, CTRL_REPOS);
    return r;
}

HIGHCODE static int adresse(uint32_t a) {
    if (envoyer((uint8_t)(a >> 16)) || envoyer((uint8_t)(a >> 8)) || envoyer((uint8_t)a)) return EEPROM_ERR_DELAI;
    return 0;
}

// Waits for the end of an erase or a write: bit 0 of the status at 0.
HIGHCODE static int attendre_fin_operation(void) {
    for (uint32_t i = 0; i < ATTENTE_MAX; i++) {
        uint8_t tampon, etat;
        debut(OP_ETAT);
        if (recevoir(&tampon) || recevoir(&etat)) { fin(); return EEPROM_ERR_DELAI; }
        if (fin()) return EEPROM_ERR_DELAI;
        if (!(etat & 1)) return 0;
    }
    return EEPROM_ERR_DELAI;
}

HIGHCODE static void ouvrir(void) {
    ECRIRE(ACCES_PROTEGE, 0x57); ECRIRE(ACCES_PROTEGE, 0xA8);
    ECRIRE(ROM_CFG, LIRE(ROM_CFG) | ROM_ACCES);
    ECRIRE(ACCES_PROTEGE, 0x00);
    ECRIRE(FLASH_CTRL, CTRL_RAZ);
    debut(OP_REVEIL);
    fin();
}

HIGHCODE static void refermer(void) {
    ECRIRE(ACCES_PROTEGE, 0x57); ECRIRE(ACCES_PROTEGE, 0xA8);
    ECRIRE(ROM_CFG, LIRE(ROM_CFG) & ROM_GARDER);
    ECRIRE(ACCES_PROTEGE, 0x00);
}

HIGHCODE static int debloquer(void) {
    debut(OP_DEBLOQUER);
    return fin();
}

HIGHCODE void eeprom_repos(void) { ouvrir(); refermer(); }

HIGHCODE int eeprom_effacer_256(uint32_t decalage) {
    if ((decalage & 0xFF) || decalage >= TAILLE_EEPROM) return EEPROM_ERR_ARG;
    ouvrir();
    int r = debloquer();
    if (!r) { debut(OP_EFFACER_256); r = adresse(BASE_EEPROM + decalage); int f = fin(); if (!r) r = f; }
    if (!r) r = attendre_fin_operation();
    refermer();
    return r;
}

// Read through the controller, controller already open. If "attendu" is given, compares instead of copying.
HIGHCODE static int lire_ouvert(uint32_t decalage, uint8_t *d, const uint8_t *attendu, int n) {
    debut(OP_LIRE);
    int r = adresse(BASE_EEPROM + decalage);
    for (int i = 0; i < 2 && !r; i++) r = envoyer(0);   // two dummy bytes before the data
    for (int i = 0; i < n && !r; i++) {
        uint8_t v;
        r = recevoir(&v);
        if (r) break;
        if (attendu) { if (v != attendu[i]) r = EEPROM_ERR_VERIF; }
        else d[i] = v;
    }
    int f = fin(); if (!r) r = f;
    return r;
}

HIGHCODE static int arguments_valides(uint32_t decalage, int n) {
    return n >= 1 && n <= 256 && decalage + (uint32_t)n <= TAILLE_EEPROM && ((decalage & 0xFF) + (uint32_t)n) <= 256;
}

HIGHCODE int eeprom_lire(uint32_t decalage, uint8_t *d, int n) {
    if (!arguments_valides(decalage, n)) return EEPROM_ERR_ARG;
    ouvrir();
    int r = lire_ouvert(decalage, d, 0, n);
    refermer();
    return r;
}

HIGHCODE int eeprom_ecrire(uint32_t decalage, const uint8_t *d, int n) {
    if (!arguments_valides(decalage, n)) return EEPROM_ERR_ARG;
    ouvrir();
    int r = debloquer();
    if (!r) {
        debut(OP_ECRIRE);
        r = adresse(BASE_EEPROM + decalage);
        for (int i = 0; i < n && !r; i++) r = envoyer(d[i]);
        int f = fin(); if (!r) r = f;
    }
    if (!r) r = attendre_fin_operation();
    // Read back through the controller (a direct read on the bus does not return the EEPROM content).
    if (!r) r = lire_ouvert(decalage, 0, d, n);
    refermer();
    return r;
}
