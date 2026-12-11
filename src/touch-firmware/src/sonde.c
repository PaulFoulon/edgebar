// SPDX-License-Identifier: GPL-3.0-or-later
// PROBE IMAGE — step 1 of the trials on the Edge over the USB-C cable alone.
//
// It does only one thing: set the bootloader marker in the EEPROM, then restart the chip. Right after it is
// written and the "83 00" that starts it, the touch panel must therefore come back by itself as the bootloader
// (4348:55E0), without going through the image's USB. Any firmware can then be written again right away.
//
// What this step proves on the real chip, with as little code as possible: the jump to 0x1000, the startup
// (copy to RAM, interrupt table), the EEPROM driver and the reset. That is exactly the rescue path that all the
// following steps depend on. No fast clock, no USB, no touch.
#include "materiel/systeme.h"
#include "materiel/iap.h"

int main(void) {
    // Startup clock (the safest one). Three attempts, then a reset that starts three more.
    for (int i = 0; i < 3; i++) {
        iap_entrer();             // only returns on failure
        attendre_us(100000);
    }
    remise_a_zero();
}

// The probe enables no interrupt; these handlers only fill the table.
__attribute__((interrupt("machine"))) HIGHCODE void interruption_inconnue(void) { remise_a_zero(); }
__attribute__((interrupt("machine"))) HIGHCODE void interruption_tmr0(void)     { remise_a_zero(); }
__attribute__((interrupt("machine"))) HIGHCODE void interruption_gpio_a(void)   { remise_a_zero(); }
__attribute__((interrupt("machine"))) HIGHCODE void interruption_usb(void)      { remise_a_zero(); }
