// SPDX-License-Identifier: GPL-3.0-or-later
// Software I²C to the touch controller: SDA = PA12, SCL = PA13 (like the original firmware),
// and "frame ready" signal on PA15.
#pragma once
#include <stdint.h>
#include "../logique/oth.h"

extern const oth_bus bus_materiel;      // connects the controller driver (logique/oth.c) to these pins

void i2c_demarrer(void);                // pins idle (floating inputs)
// If SDA is held low: up to 9 clock pulses then a STOP. Returns 0 if the bus was free, the number of pulses given
// if it was cleared, -1 if it is still stuck.
int  i2c_debloquer(void);
// Touch controller reset, like the original firmware before each controller start:
// PA14 and PA15 as outputs at 1; 30 ms; PA15 to 0; 20 ms; PA14 (reset) to 0; 50 ms; PA14 to 1; 50 ms;
// then PA15 becomes an input again ("frame ready" signal).
void controleur_reinitialiser(void);
void controleur_relacher(void);         // on failure: PA14 and PA15 as floating inputs, like the original
void trame_signal_configurer(void);     // PA15: floating input (like the original), interrupt on falling edge
int  trame_signal_actif(void);          // 1 if PA15 is low (safety net if the interrupt is missed)
extern volatile uint8_t trame_prete;    // set by the PA15 interrupt
extern volatile uint16_t trame_interruptions;   // number of PA15 interrupts (diagnostics, saturating)
// Pin levels read (diagnostics): bit 0 SDA/PA12, bit 1 SCL/PA13, bit 2 RESET/PA14, bit 3 INT/PA15.
uint8_t broches_niveaux(void);
