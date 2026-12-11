// SPDX-License-Identifier: GPL-3.0-or-later
#include "i2c_logiciel.h"
#include "ch57x.h"
#include "systeme.h"
#include "../config.h"

#define SDA FL_BROCHE_SDA
#define SCL FL_BROCHE_SCL

// Frame transfers (≈ 700 bits every 10 ms) run from RAM, like attendre_us: from the flash, the code cost ≈ 7 µs per
// bit on top of the pauses (reading one frame: 7.7 ms measured on 9 Dec 2026, for 2 × 2 µs of pause per bit). The
// small pin functions are therefore inlined into their callers (EN_LIGNE), and the protocol functions placed in RAM
// (HIGHCODE).
#define EN_LIGNE static inline __attribute__((always_inline))

// Clock half-period: config.h (FL_I2C_DEMI_PERIODE_US).
EN_LIGNE void pause(void) { attendre_us(FL_I2C_DEMI_PERIODE_US); }

// Pin modes, same registers as the original firmware.
EN_LIGNE void entree_flottante(uint32_t b) { R32_PA_PD_DRV &= ~b; R32_PA_PU &= ~b; R32_PA_DIR &= ~b; }
EN_LIGNE void sortie(uint32_t b)           { R32_PA_PD_DRV &= ~b; R32_PA_DIR |= b; }
EN_LIGNE void haut(uint32_t b)             { R32_PA_OUT = R32_PA_OUT | b; }   // SCL, PA14, PA15 (never SDA)
EN_LIGNE void bas(uint32_t b)              { R32_PA_CLR = b; }
EN_LIGNE int  lire_sda(void)               { return (R32_PA_PIN & SDA) != 0; }

// SDA as open drain: a 0 pulls the line low, a 1 RELEASES it (the bus pull-up resistor, plus the chip's internal
// pull-up). The driver therefore never drives SDA high, and cannot fight the controller when it acknowledges or
// sends a 0. The original firmware did drive SDA high: the bit-accurate simulation (tests/tests_i2c.c) showed a brief
// short circuit at the "not acknowledge" that ends each read.
// An external pull-up resistor is known to be present: the original firmware reads acknowledgements with SDA as a
// floating input. SCL stays a driven output, as in the original firmware.
EN_LIGNE void sda_bas(void)     { bas(SDA); sortie(SDA); }
EN_LIGNE void sda_relache(void) { R32_PA_PD_DRV &= ~SDA; R32_PA_PU |= SDA; R32_PA_DIR &= ~SDA; }

void i2c_demarrer(void) { entree_flottante(SDA | SCL); }

HIGHCODE static void debut(void) {
    bas(SCL); sortie(SCL); pause();
    sda_relache(); haut(SCL); pause();
    sda_bas(); pause();            // SDA falls while SCL is high: START
    bas(SCL); pause();
}

HIGHCODE static void fin(void) {
    sda_bas(); pause();
    haut(SCL); pause();
    sda_relache(); pause();        // SDA rises while SCL is high: STOP
    entree_flottante(SDA | SCL);   // bus released, like the original firmware
}

// Returns 0 if the byte is acknowledged.
HIGHCODE static int ecrire_octet(uint8_t v) {
    for (int i = 0; i < 8; i++, v = (uint8_t)(v << 1)) {
        if (v & 0x80) sda_relache(); else sda_bas();
        pause(); haut(SCL); pause(); bas(SCL);
    }
    sda_relache(); pause();        // the controller acknowledges by pulling SDA low
    haut(SCL); pause();
    int nack = lire_sda();
    bas(SCL); pause();
    return nack;
}

HIGHCODE static uint8_t lire_octet(int acquitter) {
    uint8_t v = 0;
    sda_relache();
    for (int i = 0; i < 8; i++) {
        pause(); haut(SCL); pause();
        v = (uint8_t)((v << 1) | lire_sda());
        bas(SCL);
    }
    if (acquitter) sda_bas(); else sda_relache();
    pause(); haut(SCL); pause(); bas(SCL); pause();
    return v;
}

// Bus clear (the usual method, NXP UM10204 § 3.1.16): if a slave was interrupted in the middle of a byte and holds
// SDA low, up to 9 clock pulses let it finish its byte; then a STOP returns the bus to idle.
HIGHCODE int i2c_debloquer(void) {
    sda_relache(); pause();
    if (lire_sda()) { entree_flottante(SDA | SCL); return 0; }       // bus free: nothing to do
    bas(SCL); sortie(SCL); pause();
    int n = 0;
    while (n < 9 && !lire_sda()) { haut(SCL); pause(); bas(SCL); pause(); n++; }
    fin();                                                           // STOP, then SDA and SCL released
    pause();
    return lire_sda() ? n : -1;
}

HIGHCODE static int sonder(uint8_t adr7) {
    debut();
    int nack = ecrire_octet((uint8_t)(adr7 << 1));
    fin();
    return nack;
}

HIGHCODE static int ecrire(uint8_t adr7, const uint8_t *d, int n) {
    debut();
    int err = ecrire_octet((uint8_t)(adr7 << 1));
    for (int i = 0; i < n && !err; i++) err = ecrire_octet(d[i]);
    fin();
    return err;
}

HIGHCODE static int lire(uint8_t adr7, uint8_t *d, int n) {
    debut();
    if (ecrire_octet((uint8_t)((adr7 << 1) | 1))) { fin(); return 1; }
    for (int i = 0; i < n; i++) d[i] = lire_octet(i < n - 1);
    fin();
    return 0;
}

static void attendre(uint32_t ms) { attendre_ms(ms); }

const oth_bus bus_materiel = { sonder, ecrire, lire, attendre };

// ---------- controller reset (PA14) and "frame ready" signal (PA15) ----------
volatile uint8_t trame_prete;
volatile uint16_t trame_interruptions;

uint8_t broches_niveaux(void) {
    uint32_t p = R32_PA_PIN;
    return (uint8_t)(((p & SDA) ? 1 : 0) | ((p & SCL) ? 2 : 0) | ((p & FL_BROCHE_RST) ? 4 : 0) | ((p & FL_BROCHE_INT) ? 8 : 0));
}

// Strong output ("20 mA" mode of the WCH SDK: PD_DRV and DIR at 1), like the original for these two pins.
EN_LIGNE void sortie_forte(uint32_t b) { R32_PA_PD_DRV |= b; R32_PA_DIR |= b; }

void controleur_reinitialiser(void) {
    uint32_t rst = FL_BROCHE_RST, intr = FL_BROCHE_INT;
    R16_PA_INT_EN &= (uint16_t)~intr;            // no PA15 interrupt while we drive it
    sortie_forte(rst | intr);
    haut(intr); haut(rst);   attendre_ms(30);
    bas(intr);               attendre_ms(20);
    bas(rst);                attendre_ms(50);    // reset active
    haut(rst);               attendre_ms(50);    // end of reset, PA15 still held low
    entree_flottante(intr);  attendre_ms(50);    // PA15 handed back to the controller
}

void controleur_relacher(void) { entree_flottante(FL_BROCHE_RST | FL_BROCHE_INT); }

void trame_signal_configurer(void) {
    uint32_t b = FL_BROCHE_INT;
    R32_PA_PD_DRV &= ~b; R32_PA_PU &= ~b; R32_PA_DIR &= ~b;     // floating input, like the original
    R16_PA_INT_MODE |= (uint16_t)b;                              // on the falling…
    R32_PA_CLR = b;                                              // …edge
    R16_PA_INT_IF = (uint16_t)b;
    R16_PA_INT_EN |= (uint16_t)b;
    irq_activer(IRQ_GPIO_A);
}

int trame_signal_actif(void) { return (R32_PA_PIN & FL_BROCHE_INT) == 0; }

// Like the original firmware: clear, disable the interrupt, notify the main loop,
// which enables it again after reading the frame.
__attribute__((interrupt("machine"))) HIGHCODE void interruption_gpio_a(void) {
    if (R16_PA_INT_IF & FL_BROCHE_INT) {
        R16_PA_INT_IF = (uint16_t)FL_BROCHE_INT;
        irq_desactiver(IRQ_GPIO_A);
        trame_prete = 1;
        if (trame_interruptions != 0xFFFF) trame_interruptions = (uint16_t)(trame_interruptions + 1);
    } else {
        R16_PA_INT_IF = 0xFFFF;
    }
}
