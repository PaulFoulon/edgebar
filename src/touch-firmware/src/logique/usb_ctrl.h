// SPDX-License-Identifier: GPL-3.0-or-later
// USB control requests (endpoint 0): descriptors, address, configuration, HID requests.
// Pure logic: the hardware driver (materiel/usb_ch57x.c) passes it the SETUP packets and applies the response.
//
// Interfaces (91-byte configuration, like the original touch panel):
//   0: touch screen (reports 13, 10, 33), endpoint 1 IN
//   1: absolute mouse (report 7), endpoint 3 IN
//   2: rescue (reports 0x50 IN / 0x51 OUT), endpoint 2 IN and OUT
#pragma once
#include <stdint.h>

#define USB_EP_TACTILE   1
#define USB_EP_SECOURS   2
#define USB_EP_SOURIS    3

typedef enum {
    CTRL_REFUS = 0,     // STALL
    CTRL_ENVOI,         // IN data stage: *data, *len (already limited by wLength)
    CTRL_RECEPTION,     // OUT data stage expected: call usb_ctrl_donnees()
    CTRL_ACCUSE,        // no data: status stage only
} ctrl_reponse;

ctrl_reponse usb_ctrl_setup(const uint8_t setup[8], const uint8_t **data, uint16_t *len);
void         usb_ctrl_donnees(const uint8_t *d, int n);   // data of a SET_REPORT

// SET_ADDRESS: the address only applies AFTER the status stage. Returns the address to apply, then 0.
uint8_t usb_ctrl_adresse_en_attente(void);
uint8_t usb_ctrl_configuration(void);
void    usb_ctrl_reinitialiser(void);                     // bus reset

// Provided by the application (main.c, or the tests): request received on the rescue interface.
void fl_question_secours(const uint8_t *d, int n);

extern const uint8_t usb_desc_appareil[18];
const uint8_t *usb_ctrl_config(void);   // full configuration (91 bytes)
