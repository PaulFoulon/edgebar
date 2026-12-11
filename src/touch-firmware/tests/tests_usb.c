// SPDX-License-Identifier: GPL-3.0-or-later
// Offline tests of the USB driver (materiel/usb_ch57x.c), against a SIMULATED CH57x USB controller.
//
// The simulator plays the host and the chip's USB controller: it puts a SETUP or OUT packet in the buffer of the
// endpoint concerned, sets the status registers as the controller would (endpoint number, token, data toggle),
// calls the driver's interrupt handler, then reads what the driver prepared: length, ACK/NAK/STALL response,
// DATA0/DATA1 toggle. It rejects any response that would break the USB protocol: wrong toggle, missing status
// stage, address applied too early, more data than requested, etc.
//
// Register semantics taken from CH573SFR.h and the USB example of the WCH kit (read only).
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>

// ---------- simulated registers (must come before including the driver) ----------
static uint8_t reg_usb[0x100], reg_sys[0x200], reg_pfic[0x1000];
static volatile void *sim_reg(uint32_t a) {
    if (a >= 0x40008000u && a < 0x40008100u) return &reg_usb[a - 0x40008000u];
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

// systeme.c is not built here
static int irq_usb_activee;
void irq_activer(int n) { if (n == IRQ_USB) irq_usb_activee = 1; }
void irq_desactiver(int n) { (void)n; }
void attendre_us(uint32_t us) { (void)us; }

#include "../src/materiel/usb_ch57x.c"     // direct access to the driver's static buffers
#include "../src/logique/secours.h"
#include "../src/logique/hid.h"
#include "../src/config.h"

static int echecs, total;
#define VERIFIE(cond, ...) do { total++; if (!(cond)) { echecs++; printf("FAILED %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

// ---------- simulated application (like main.c) ----------
static int demandes_chargeur, validations;
static uint8_t rep_secours[64];
void fl_question_secours(const uint8_t *d, int n) {
    int nrep;
    secours_action a = secours_traiter(d, n, rep_secours, &nrep);
    usb_envoyer(USB_EP_SECOURS, rep_secours, nrep);
    if (a == SECOURS_VALIDER) validations++;
    if (a == SECOURS_ENTRER_IAP) demandes_chargeur++;   // the real firmware calls iap_entrer()
}

// ---------- simulated USB controller ----------
static int infractions;

static void infraction(const char *m) { infractions++; printf("  USB violation: %s\n", m); }

static void interruption(uint8_t st, uint8_t fg) {
    R8_USB_INT_ST = st; R8_USB_INT_FG = fg;
    interruption_usb();
}

// IN token on endpoint ep: returns the length sent, -1 if NAK, -2 if STALL; checks the expected toggle.
static int jeton_in(uint8_t ep, uint8_t *data, int bascule_attendue) {
    uint8_t ctrl = ep == 0 ? R8_UEP0_CTRL : ep == 1 ? R8_UEP1_CTRL : ep == 2 ? R8_UEP2_CTRL : R8_UEP3_CTRL;
    uint8_t res = ctrl & MASK_UEP_T_RES;
    if (res == UEP_T_RES_NAK) return -1;
    if (res == UEP_T_RES_STALL) return -2;
    int n = ep == 0 ? R8_UEP0_T_LEN : ep == 1 ? R8_UEP1_T_LEN : ep == 2 ? R8_UEP2_T_LEN : R8_UEP3_T_LEN;
    const uint8_t *src = ep == 0 ? tampon_ep0 : ep == 1 ? tampon_ep1 : ep == 2 ? tampon_ep2 + 64 : tampon_ep3;
    int bascule = (ctrl & RB_UEP_T_TOG) ? 1 : 0;
    if (ep == 0 && bascule_attendue >= 0 && bascule != bascule_attendue) infraction("endpoint 0: wrong DATA toggle on IN");
    if (data) memcpy(data, src, (size_t)n);
    if (ep != 0 && (ctrl & RB_UEP_AUTO_TOG)) {   // automatic toggle: the controller flips it itself
        uint8_t *c = ep == 1 ? (uint8_t *)&R8_UEP1_CTRL : ep == 2 ? (uint8_t *)&R8_UEP2_CTRL : (uint8_t *)&R8_UEP3_CTRL;
        *c ^= RB_UEP_T_TOG;
    }
    interruption((uint8_t)(UIS_TOKEN_IN | ep), RB_UIF_TRANSFER);
    return n;
}

// OUT token on endpoint ep with n bytes; returns 0 if ACK, -1 if NAK, -2 if STALL.
static int jeton_out(uint8_t ep, const uint8_t *d, int n, int bascule) {
    uint8_t ctrl = ep == 0 ? R8_UEP0_CTRL : R8_UEP2_CTRL;
    uint8_t res = ctrl & MASK_UEP_R_RES;
    if (res == UEP_R_RES_NAK) return -1;
    if (res == UEP_R_RES_STALL) return -2;
    int attendue = (ctrl & RB_UEP_R_TOG) ? 1 : 0;
    uint8_t *dst = ep == 0 ? tampon_ep0 : tampon_ep2;
    if (n) memcpy(dst, d, (size_t)n);
    R8_USB_RX_LEN = (uint8_t)n;
    uint8_t st = (uint8_t)(UIS_TOKEN_OUT | ep | (bascule == attendue ? RB_UIS_TOG_OK : 0));
    if (ep == 0 && bascule != attendue) infraction("endpoint 0: unexpected OUT toggle");
    if (ep != 0 && (ctrl & RB_UEP_AUTO_TOG) && bascule == attendue) {
        uint8_t *c = (uint8_t *)&R8_UEP2_CTRL; *c ^= RB_UEP_R_TOG;
    }
    interruption(st, RB_UIF_TRANSFER);
    return 0;
}

static void setup(const uint8_t s[8]) {
    memcpy(tampon_ep0, s, 8);
    R8_USB_RX_LEN = 8;
    interruption(0x30 | RB_UIS_SETUP_ACT, RB_UIF_TRANSFER);   // SETUP token: token field "11" + SETUP_ACT
}

// Complete control transfer, host side. Returns the length received (IN), 0 (no data / OUT succeeded), or
// -2 if the device refused (STALL).
static int controle(uint8_t type, uint8_t req, uint16_t valeur, uint16_t index, uint16_t wlength,
                    uint8_t *data, const uint8_t *donnees_out) {
    uint8_t s[8] = { type, req, (uint8_t)valeur, (uint8_t)(valeur >> 8), (uint8_t)index, (uint8_t)(index >> 8),
                     (uint8_t)wlength, (uint8_t)(wlength >> 8) };
    setup(s);
    int bascule = 1;
    if (type & 0x80) {                                     // IN data
        int recu = 0;
        for (;;) {
            uint8_t paquet[64];
            int n = jeton_in(0, paquet, bascule);
            if (n == -2) return -2;
            if (n < 0) { infraction("NAK in the IN data stage"); return -1; }
            if (recu + n > wlength) infraction("more data than wLength");
            if (data) memcpy(data + recu, paquet, (size_t)n);
            recu += n; bascule ^= 1;
            if (n < 64 || recu >= wlength) break;       // short packet, or wLength reached: end of the data
        }
        // status stage: empty OUT in DATA1
        if (jeton_out(0, 0, 0, 1) != 0) infraction("OUT status stage refused");
        return recu;
    }
    if (wlength && donnees_out) {                          // OUT data
        int r = jeton_out(0, donnees_out, wlength, 1);
        if (r == -2) return -2;
        if (r != 0) { infraction("OUT data refused"); return -1; }
    }
    // status stage: empty IN in DATA1
    int n = jeton_in(0, 0, 1);
    if (n == -2) return -2;
    if (n != 0) infraction("IN status stage: packet not empty, or NAK");
    return 0;
}

int main(void) {
    usb_demarrer();
    VERIFIE(irq_usb_activee && (R8_USB_CTRL & RB_UC_DEV_PU_EN) && (R8_UDEV_CTRL & RB_UD_PORT_EN), "start: USB on, port open, interrupt enabled");
    VERIFIE(R8_UEP4_1_MOD == RB_UEP1_TX_EN && R8_UEP2_3_MOD == (RB_UEP2_RX_EN | RB_UEP2_TX_EN | RB_UEP3_TX_EN), "endpoints 1, 2 (IN+OUT) and 3 enabled");

    // Bus reset
    interruption(0, RB_UIF_BUS_RST);
    VERIFIE(R8_USB_DEV_AD == 0 && !usb_pret(), "bus reset: address 0, not configured");

    uint8_t buf[1024];
    // 1. Like macOS: first 8 bytes of the device descriptor, then a reset
    int n = controle(0x80, 0x06, 0x0100, 0, 64, buf, 0);
    VERIFIE(n == 18 && buf[0] == 18 && buf[1] == 1 && buf[7] == 64, "device descriptor (wLength 64): 18 bytes");
    interruption(0, RB_UIF_BUS_RST);

    // 2. SET_ADDRESS: the address only applies after the status stage
    uint8_t s_adr[8] = { 0x00, 0x05, 23, 0, 0, 0, 0, 0 };
    setup(s_adr);
    VERIFIE(R8_USB_DEV_AD == 0, "SET_ADDRESS: address not applied yet during the SETUP stage");
    n = jeton_in(0, 0, 1);
    VERIFIE(n == 0 && (R8_USB_DEV_AD & 0x7F) == 23, "SET_ADDRESS: address 23 applied after the status stage");

    // 3. Full descriptors
    n = controle(0x80, 0x06, 0x0100, 0, 18, buf, 0);
    VERIFIE(n == 18 && buf[8] == 0xC0 && buf[9] == 0x27, "full device descriptor, VID 27C0");
    n = controle(0x80, 0x06, 0x0200, 0, 9, buf, 0);
    VERIFIE(n == 9 && buf[2] == 91, "configuration, first 9 bytes: total length 91");
    n = controle(0x80, 0x06, 0x0200, 0, 255, buf, 0);
    VERIFIE(n == 91 && buf[4] == 3, "full configuration in two packets (64 + 27)");
    n = controle(0x80, 0x06, 0x0300, 0, 255, buf, 0);
    VERIFIE(n == 4 && buf[2] == 0x09 && buf[3] == 0x04, "string 0: language");
    n = controle(0x80, 0x06, 0x0303, 0x0409, 2, buf, 0);
    VERIFIE(n == 2 && buf[1] == 3, "serial number, first 2 bytes (like macOS)");
    int lg = buf[0];
    n = controle(0x80, 0x06, 0x0303, 0x0409, (uint16_t)lg, buf, 0);
    VERIFIE(n == lg && hid_mode() == HID_MODE_SOURIS, "full serial number (%d bytes); the mode stays mouse", lg);
    n = controle(0x80, 0x06, 0x0302, 0x0409, 255, buf, 0);
    VERIFIE(n > 2 && buf[1] == 3, "product string");
    VERIFIE(controle(0x80, 0x06, 0x0309, 0x0409, 255, buf, 0) == -2, "string that does not exist: STALL");

    // 4. SET_CONFIGURATION
    VERIFIE(controle(0x00, 0x09, 1, 0, 0, 0, 0) == 0 && usb_pret(), "SET_CONFIGURATION 1: configured");

    // 5. HID report descriptors (touch: 765 bytes, 12 packets)
    n = controle(0x81, 0x06, 0x2200, 0, 1024, buf, 0);
    VERIFIE(n == hid_desc_tactile_taille && memcmp(buf, hid_desc_tactile, (size_t)n) == 0, "full touch descriptor (%d bytes), exact content", n);
    n = controle(0x81, 0x06, 0x2200, 1, 1024, buf, 0);
    VERIFIE(n == hid_desc_souris_taille && memcmp(buf, hid_desc_souris, (size_t)n) == 0, "mouse descriptor (%d bytes)", n);
    n = controle(0x81, 0x06, 0x2200, 2, 1024, buf, 0);
    VERIFIE(n == hid_desc_secours_taille && buf[1] == 0x0A && buf[2] == 0xFF, "rescue descriptor (page 0xFF0A)");
    n = controle(0x81, 0x06, 0x2200, 0, 128, buf, 0);
    VERIFIE(n == 128, "touch descriptor limited to wLength = 128 (two full packets, no empty packet)");

    // 6. HID requests
    VERIFIE(controle(0x21, 0x0A, 0, 0, 0, 0, 0) == 0, "SET_IDLE accepted");
    uint8_t mode2[3] = { 33, 2, 0 };
    VERIFIE(controle(0x21, 0x09, 0x0321, 0, 3, 0, mode2) == 0 && hid_mode() == HID_MODE_MULTIPOINT, "SET_REPORT feature 33 = 2: multi-touch");
    n = controle(0xA1, 0x01, 0x0321, 0, 3, buf, 0);
    VERIFIE(n == 3 && buf[1] == 2, "GET_REPORT feature 33 reads back 2");
    n = controle(0xA1, 0x01, 0x030A, 0, 2, buf, 0);
    VERIFIE(n == 2 && buf[1] == 10, "GET_REPORT feature 10: 10 fingers");
    VERIFIE(controle(0xC0, 0x42, 0, 0, 4, buf, 0) == -2, "unknown vendor request: STALL");
    VERIFIE(controle(0x80, 0x06, 0x0100, 0, 18, buf, 0) == 18, "after a STALL, endpoint 0 answers again");

    // 7. Rescue through endpoint 2 OUT (what EdgeBar does)
    uint8_t q[64] = { 0x51, 0xFB, 0x02 };
    VERIFIE(jeton_out(2, q, 64, 0) == 0, "request 51 FB 02 accepted on endpoint 2");
    n = jeton_in(2, buf, -1);
    VERIFIE(n == 64 && buf[0] == 0x50 && memcmp(buf + 1, FL_VERSION, strlen(FL_VERSION)) == 0, "reply 50 + version on endpoint 2 IN");
    VERIFIE(jeton_in(2, buf, -1) == -1, "nothing more to send afterwards: NAK");
    uint8_t q10[64] = { 0x51, 0xFB, 0x10 };
    jeton_out(2, q10, 64, 1); n = jeton_in(2, buf, -1);
    VERIFIE(validations == 1 && n == 64 && buf[1] == 0xA1 && buf[2] == 0x10, "51 FB 10: trial confirmed, reply 50 A1 10");
    uint8_t q01[64] = { 0x51, 0xFB, 0x01 };
    jeton_out(2, q01, 64, 0);
    VERIFIE(demandes_chargeur == 1, "51 FB 01: switch to the bootloader requested");
    jeton_in(2, buf, -1);
    uint8_t mauvaise[64] = { 0x51, 0xFB, 0x02 };
    int avant = demandes_chargeur;
    jeton_out(2, mauvaise, 64, 0);   // repeated toggle (duplicate packet): ignored
    VERIFIE(jeton_in(2, buf, -1) == -1 && demandes_chargeur == avant, "duplicate OUT packet (wrong toggle) ignored");

    // 8. Rescue through SET_REPORT on endpoint 0 (another path macOS may take)
    uint8_t q2[64] = { 0x51, 0xFB, 0x00 };
    VERIFIE(controle(0x21, 0x09, 0x0251, 2, 64, 0, q2) == 0, "output SET_REPORT 0x51 on endpoint 0");
    n = jeton_in(2, buf, -1);
    VERIFIE(n == 64 && buf[1] == 0xA1 && buf[2] == 0x01, "reply 50 A1 01 on endpoint 2 IN");

    // 9. HID reports on endpoints 1 and 3
    fl_contact c[1] = { { 1, 0, 1000, 2000 } };
    uint8_t r[54];
    hid_rapport_multipoint(c, 1, 0, r);
    VERIFIE(usb_envoyer(1, r, 54) == 1 && usb_envoyer(1, r, 54) == 0, "endpoint 1: one report at a time (the second is refused until the first has gone)");
    n = jeton_in(1, buf, -1);
    VERIFIE(n == 54 && buf[0] == 13 && usb_envoyer(1, r, 54) == 1, "report 13 sent, endpoint 1 is free again");
    jeton_in(1, buf, -1);
    hid_rapport_souris(c, 1, r);
    VERIFIE(usb_envoyer(3, r, 7) == 1 && jeton_in(3, buf, -1) == 7 && buf[0] == 7, "mouse report 7 on endpoint 3");
    VERIFIE(usb_envoyer(4, r, 7) == 0 && usb_envoyer(1, r, 65) == 0, "invalid endpoint or length refused");

    // 10. Bus reset while running (found in code review: the panel also goes back to mouse mode)
    hid_regler_mode(HID_MODE_MULTIPOINT);
    usb_envoyer(1, r, 54);
    interruption(0, RB_UIF_BUS_RST);
    VERIFIE(hid_mode() == HID_MODE_SOURIS, "bus reset: back to mouse mode, as at power-on");
    VERIFIE(R8_USB_DEV_AD == 0 && !usb_pret() && jeton_in(1, buf, -1) == -1 && usb_envoyer(1, r, 54) == 1, "reset: address 0, pending sends dropped, endpoints free");

    VERIFIE(infractions == 0, "no USB protocol violation");
    printf("%d test(s) USB, %d failure(s)\n", total, echecs);
    return echecs ? 1 : 0;
}
