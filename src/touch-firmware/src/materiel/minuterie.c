// SPDX-License-Identifier: GPL-3.0-or-later
// Registers and values: CH573SFR.h (WCH kit): R32_TMR0_CNT_END, R8_TMR0_CTRL_MOD (clear then count),
// R8_TMR0_INTER_EN / R8_TMR0_INT_FLAG (end of period), interrupt no. 16.
#include "minuterie.h"
#include "ch57x.h"
#include "systeme.h"
#include "iap.h"
#include "../logique/essai.h"

// 30,000,000 cycles = 0.5 s at 60 MHz. If the fast clock had not started, the chip runs slower and the ticks get
// longer, but they still come: the return to the bootloader still happens, just later.
#define PERIODE 30000000u

static volatile uint32_t tics;      // ends of period since start-up
static volatile uint8_t  active;

void minuterie_demarrer(void) {
    R32_TMR0_CNT_END = PERIODE;
    R8_TMR0_CTRL_MOD = RB_TMR_ALL_CLEAR;
    R8_TMR0_CTRL_MOD = RB_TMR_COUNT_EN;
    R8_TMR0_INT_FLAG = RB_TMR_IF_CYC_END;
    R8_TMR0_INTER_EN = RB_TMR_IE_CYC_END;
    irq_activer(IRQ_TMR0);
    active = 1;
}

// Consistent read (ticks, counter). If the end of period has happened but its interrupt has not been served yet
// (read from another interrupt, or interrupts disabled), the counter has already restarted from 0 without tics
// having moved: the period is then counted here, otherwise time would go back by 0.5 s.
static void lire(uint32_t *t, uint32_t *c) {
    uint32_t a, b; uint8_t f;
    do {
        a = tics;
        b = R32_TMR0_COUNT;
        f = R8_TMR0_INT_FLAG & RB_TMR_IF_CYC_END;
    } while (a != tics);
    if (f && b < PERIODE / 2) a++;
    *t = a; *c = b;
}

uint32_t minuterie_us(void) {       // overflows after 71.6 min: for short durations only
    if (!active) return 0;
    uint32_t t, c; lire(&t, &c);
    return t * (PERIODE / 60u) + c / 60u;
}

uint32_t minuterie_100us(void) {    // overflows after 4.97 days; since 2^32 is a multiple of 2^16, the low 16 bits
    if (!active) return 0;          // (HID scan time) stay continuous even then
    uint32_t t, c; lire(&t, &c);
    return t * (PERIODE / 6000u) + c / 6000u;
}

__attribute__((interrupt("machine"))) HIGHCODE void interruption_tmr0(void) {
    R8_TMR0_INT_FLAG = RB_TMR_IF_CYC_END;
    tics = tics + 1;
#if defined(FL_ESSAI_SECONDES)
    if (essai_tic()) iap_entrer();   // returns only on failure: tried again at the next tick
#endif
}
