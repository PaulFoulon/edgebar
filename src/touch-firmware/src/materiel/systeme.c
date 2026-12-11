// SPDX-License-Identifier: GPL-3.0-or-later
#include "systeme.h"
#include "ch57x.h"
#include "eeprom.h"

// Always inlined: the protected access window is short, it must contain no call or return, and a function in RAM
// must not fetch these instructions from the flash.
#define EN_LIGNE __attribute__((always_inline)) static inline
EN_LIGNE void acces_protege(void) { R8_SAFE_ACCESS_SIG = 0x57; R8_SAFE_ACCESS_SIG = 0xA8; }
EN_LIGNE void acces_ferme(void)   { R8_SAFE_ACCESS_SIG = 0; }

// System clock on the PLL, 60 MHz (needed for USB).
// Sequence and values as observed in the original firmware (called with 0x48); runs from RAM, as it does there,
// because it changes the flash wait setting.
HIGHCODE void horloge_pll_60mhz(void) {
    acces_protege();
    R8_PLL_CONFIG &= (uint8_t)~0x20;
    acces_ferme();
    if (!(R8_HFCK_PWR_CTRL & RB_CLK_PLL_PON)) {
        acces_protege();
        R8_HFCK_PWR_CTRL |= RB_CLK_PLL_PON;
        acces_ferme();
        for (volatile int i = 0; i < 2000; i++) __asm__ volatile("nop");
    }
    acces_protege();
    R16_CLK_SYS_CFG = 0x40 | (0x48 & 0x1F);
    __asm__ volatile("nop; nop; nop; nop");
    acces_ferme();
    acces_protege();
    R8_FLASH_CFG = 0x03;
    acces_ferme();
}

// Busy waits, modelled on WCH's reference (mDelayuS, also used by the original firmware): a "nop; decrement; branch"
// loop on a REGISTER, run from RAM, 15 turns per µs at 60 MHz (4 cycles per turn).
// The first version counted 12 turns per µs with a "volatile" counter in memory, run from the flash: on the Edge,
// its waits lasted about 10 times too long. The real duration is measured with the timer and returned in the
// diagnostic report (page 1).
HIGHCODE void attendre_us(uint32_t us) {
    uint32_t i = us * FL_ITER_PAR_US;
    if (!i) return;
#if defined(__riscv)
    __asm__ volatile("1: nop\n\taddi %0, %0, -1\n\tbnez %0, 1b" : "+r"(i));
#else
    while (i--) { }
#endif
}
HIGHCODE void attendre_ms(uint32_t ms) {
    while (ms--) { attendre_us(1000); chien_de_garde_nourrir(); }
}

void irq_activer(int n)    { R32_PFIC_IENR0 = 1u << n; }
void irq_desactiver(int n) { R32_PFIC_IRER0 = 1u << n; }

HIGHCODE irq_etat irq_tout_couper(void) {
    irq_etat e = { R32_PFIC_ISR0 & 0xFFFFFF00u, R32_PFIC_ISR1 };   // 0–7: core exceptions, not affected
    R32_PFIC_IRER0 = 0xFFFFFFFFu;
    R32_PFIC_IRER1 = 0xFFFFFFFFu;
#if defined(__riscv)
    __asm__ volatile("fence.i");
#endif
    return e;
}
void irq_tout_retablir(irq_etat e) { R32_PFIC_IENR0 = e.r0; R32_PFIC_IENR1 = e.r1; }

// Watchdog: an 8-bit counter that overflows in about 0.5 s at 60 MHz (to be checked) and causes a reset.
// After a reset, the touch panel restarts on this firmware, which brings USB (and so the rescue path) up first.
void chien_de_garde_armer(void) {
    R8_WDOG_COUNT = 0;
    acces_protege();
    R8_RST_WDOG_CTRL |= RB_WDOG_RST_EN;
    acces_ferme();
}
void chien_de_garde_nourrir(void) { R8_WDOG_COUNT = 0; }

// Software reset, like the original firmware and WCH's SYS_ResetExecute: from RAM, flash controller put back to
// idle first, then bit 0 of R8_RST_WDOG_CTRL under protected access, without any call inside the window.
HIGHCODE void remise_a_zero(void) {
    eeprom_repos();
    acces_protege();
    R8_RST_WDOG_CTRL |= RB_SOFTWARE_RESET;
    acces_ferme();
    for (;;) { }
}
