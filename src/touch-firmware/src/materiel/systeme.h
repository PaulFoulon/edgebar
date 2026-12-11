// SPDX-License-Identifier: GPL-3.0-or-later
// Basic CH57x services: clock, waits, interrupts, watchdog, reset.
#pragma once
#include <stdint.h>

#if defined(__riscv)
// One section per function (.highcode.N), so that the linker removes the unused ones.
#define FL_TEXTE2(x) #x
#define FL_TEXTE(x) FL_TEXTE2(x)
#define HIGHCODE __attribute__((section(".highcode." FL_TEXTE(__COUNTER__)), noinline))   // runs from RAM
#else
#define HIGHCODE                                                     // syntax check on the Mac
#endif

void horloge_pll_60mhz(void);
void attendre_us(uint32_t us);
void attendre_ms(uint32_t ms);
#ifndef FL_ITER_PAR_US
#define FL_ITER_PAR_US 15         // loop turns per µs of attendre_us, at 60 MHz (like WCH's mDelayuS)
#endif

void irq_activer(int n);
void irq_desactiver(int n);

// Disables / restores ALL interrupts through the interrupt controller (PFIC), without any privileged instruction:
// works whatever the processor mode (like WCH's SYS_DisableAllIrq / SYS_RecoverIrq).
typedef struct { uint32_t r0, r1; } irq_etat;
irq_etat irq_tout_couper(void);
void     irq_tout_retablir(irq_etat e);

void chien_de_garde_armer(void);      // reset if the main loop gets stuck
void chien_de_garde_nourrir(void);
// Software reset, from RAM, after resetting the flash controller (like SYS_ResetExecute).
void remise_a_zero(void) __attribute__((noreturn));
