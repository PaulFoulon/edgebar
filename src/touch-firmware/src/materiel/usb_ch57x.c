// SPDX-License-Identifier: GPL-3.0-or-later
// Written from the register description (CH573SFR.h, WCH register names); addresses cross-checked with the
// original firmware (materiel/ch57x.h).
#include "usb_ch57x.h"
#include "ch57x.h"
#include "systeme.h"
#include "../logique/usb_ctrl.h"

// DMA buffers: in RAM, aligned; the controller only gets the low 16 bits of their address.
static uint8_t tampon_ep0[64]  __attribute__((aligned(4)));
static uint8_t tampon_ep1[64]  __attribute__((aligned(4)));   // IN only: the IN buffer is at the DMA address
static uint8_t tampon_ep2[128] __attribute__((aligned(4)));   // OUT (0–63) then IN (64–127)
static uint8_t tampon_ep3[64]  __attribute__((aligned(4)));   // IN only

enum { CTRL_LIBRE, CTRL_EN_ENVOI, CTRL_EN_RECEPTION, CTRL_ETAT_IN, CTRL_ETAT_OUT };
static uint8_t ctrl_etat;
static const uint8_t *ctrl_data;
static uint16_t ctrl_reste;
static uint8_t ctrl_zlp;               // an empty packet is due at the end of the transfer
static volatile uint8_t occupe[4];

static void ep0_morceau(void) {
    uint8_t n = ctrl_reste > 64 ? 64 : (uint8_t)ctrl_reste;
    for (uint8_t i = 0; i < n; i++) tampon_ep0[i] = ctrl_data[i];
    ctrl_data += n; ctrl_reste = (uint16_t)(ctrl_reste - n);
    R8_UEP0_T_LEN = n;
    if (n < 64) ctrl_zlp = 0;
}

static void ep0_setup(void) {
    const uint8_t *data; uint16_t len;
    ctrl_reponse r = usb_ctrl_setup(tampon_ep0, &data, &len);
    uint16_t wlength = (uint16_t)(tampon_ep0[6] | (tampon_ep0[7] << 8));
    switch (r) {
    case CTRL_ENVOI:
        ctrl_data = data; ctrl_reste = len;
        ctrl_zlp = (len < wlength) && (len % 64 == 0);
        ctrl_etat = CTRL_EN_ENVOI;
        ep0_morceau();
        R8_UEP0_CTRL = RB_UEP_R_TOG | RB_UEP_T_TOG | UEP_R_RES_ACK | UEP_T_RES_ACK;   // data in DATA1
        break;
    case CTRL_RECEPTION:
        ctrl_etat = CTRL_EN_RECEPTION;
        R8_UEP0_T_LEN = 0;
        R8_UEP0_CTRL = RB_UEP_R_TOG | RB_UEP_T_TOG | UEP_R_RES_ACK | UEP_T_RES_NAK;
        break;
    case CTRL_ACCUSE:
        ctrl_etat = CTRL_ETAT_IN;
        R8_UEP0_T_LEN = 0;
        R8_UEP0_CTRL = RB_UEP_R_TOG | RB_UEP_T_TOG | UEP_R_RES_ACK | UEP_T_RES_ACK;   // empty packet in DATA1
        break;
    default:
        ctrl_etat = CTRL_LIBRE;
        R8_UEP0_CTRL = RB_UEP_R_TOG | RB_UEP_T_TOG | UEP_R_RES_STALL | UEP_T_RES_STALL;
        break;
    }
}

static void ep0_in(void) {
    if (ctrl_etat == CTRL_EN_ENVOI && (ctrl_reste || ctrl_zlp)) {
        if (!ctrl_reste) ctrl_zlp = 0;
        ep0_morceau();
        R8_UEP0_CTRL ^= RB_UEP_T_TOG;
        return;
    }
    if (ctrl_etat == CTRL_EN_ENVOI) {          // data sent: the host ends with an empty OUT packet
        ctrl_etat = CTRL_ETAT_OUT;
        R8_UEP0_CTRL = UEP_R_RES_ACK | UEP_T_RES_NAK | RB_UEP_R_TOG;
        return;
    }
    uint8_t adr = usb_ctrl_adresse_en_attente();   // SET_ADDRESS applies after the status stage
    if (adr) R8_USB_DEV_AD = (uint8_t)((R8_USB_DEV_AD & RB_UDA_GP_BIT) | adr);
    ctrl_etat = CTRL_LIBRE;
    R8_UEP0_T_LEN = 0;
    R8_UEP0_CTRL = UEP_R_RES_ACK | UEP_T_RES_NAK;
}

static void ep0_out(void) {
    if (ctrl_etat == CTRL_EN_RECEPTION) {
        usb_ctrl_donnees(tampon_ep0, R8_USB_RX_LEN);
        ctrl_etat = CTRL_ETAT_IN;
        R8_UEP0_T_LEN = 0;
        R8_UEP0_CTRL = RB_UEP_T_TOG | UEP_R_RES_ACK | UEP_T_RES_ACK;                  // status: empty packet in DATA1
        return;
    }
    ctrl_etat = CTRL_LIBRE;                         // end of an IN transfer
    R8_UEP0_CTRL = UEP_R_RES_ACK | UEP_T_RES_NAK;
}

static void remettre_points(void) {
    R8_UEP0_CTRL = UEP_R_RES_ACK | UEP_T_RES_NAK;
    R8_UEP1_CTRL = RB_UEP_AUTO_TOG | UEP_T_RES_NAK;
    R8_UEP2_CTRL = RB_UEP_AUTO_TOG | UEP_R_RES_ACK | UEP_T_RES_NAK;
    R8_UEP3_CTRL = RB_UEP_AUTO_TOG | UEP_T_RES_NAK;
    occupe[1] = occupe[2] = occupe[3] = 0;
    ctrl_etat = CTRL_LIBRE;
}

void usb_demarrer(void) {
    R8_USB_CTRL = 0x00;
    R8_UEP4_1_MOD = RB_UEP1_TX_EN;
    R8_UEP2_3_MOD = RB_UEP2_RX_EN | RB_UEP2_TX_EN | RB_UEP3_TX_EN;
    R16_UEP0_DMA = (uint16_t)(uintptr_t)tampon_ep0;
    R16_UEP1_DMA = (uint16_t)(uintptr_t)tampon_ep1;
    R16_UEP2_DMA = (uint16_t)(uintptr_t)tampon_ep2;
    R16_UEP3_DMA = (uint16_t)(uintptr_t)tampon_ep3;
    remettre_points();
    R8_USB_DEV_AD = 0;
    R8_USB_CTRL = RB_UC_DEV_PU_EN | RB_UC_INT_BUSY | RB_UC_DMA_EN;
    R16_PIN_ANALOG_IE |= RB_PIN_USB_IE | RB_PIN_USB_DP_PU;
    R8_UDEV_CTRL = RB_UD_PD_DIS | RB_UD_PORT_EN;
    R8_USB_INT_FG = 0xFF;
    R8_USB_INT_EN = RB_UIE_SUSPEND | RB_UIE_BUS_RST | RB_UIE_TRANSFER;
    irq_activer(IRQ_USB);
}

int usb_pret(void) { return usb_ctrl_configuration() != 0; }

int usb_envoyer(uint8_t ep, const uint8_t *d, int n) {
    if (ep < 1 || ep > 3 || occupe[ep] || n > 64) return 0;
    uint8_t *t = ep == 1 ? tampon_ep1 : ep == 2 ? tampon_ep2 + 64 : tampon_ep3;
    for (int i = 0; i < n; i++) t[i] = d[i];
    occupe[ep] = 1;
    if (ep == 1)      { R8_UEP1_T_LEN = (uint8_t)n; R8_UEP1_CTRL = (uint8_t)((R8_UEP1_CTRL & ~MASK_UEP_T_RES) | UEP_T_RES_ACK); }
    else if (ep == 2) { R8_UEP2_T_LEN = (uint8_t)n; R8_UEP2_CTRL = (uint8_t)((R8_UEP2_CTRL & ~MASK_UEP_T_RES) | UEP_T_RES_ACK); }
    else              { R8_UEP3_T_LEN = (uint8_t)n; R8_UEP3_CTRL = (uint8_t)((R8_UEP3_CTRL & ~MASK_UEP_T_RES) | UEP_T_RES_ACK); }
    return 1;
}

static void fin_envoi(uint8_t ep) {
    if (ep == 1) R8_UEP1_CTRL = (uint8_t)((R8_UEP1_CTRL & ~MASK_UEP_T_RES) | UEP_T_RES_NAK);
    if (ep == 2) R8_UEP2_CTRL = (uint8_t)((R8_UEP2_CTRL & ~MASK_UEP_T_RES) | UEP_T_RES_NAK);
    if (ep == 3) R8_UEP3_CTRL = (uint8_t)((R8_UEP3_CTRL & ~MASK_UEP_T_RES) | UEP_T_RES_NAK);
    occupe[ep] = 0;
}

volatile uint32_t usb_interruptions;

__attribute__((interrupt("machine"))) HIGHCODE void interruption_usb(void) {
    usb_interruptions = usb_interruptions + 1;
    uint8_t fg = R8_USB_INT_FG;
    if (fg & RB_UIF_TRANSFER) {
        uint8_t st = R8_USB_INT_ST;
        if ((st & MASK_UIS_TOKEN) != MASK_UIS_TOKEN) {
            uint8_t ep = st & MASK_UIS_ENDP;
            if ((st & MASK_UIS_TOKEN) == UIS_TOKEN_IN) {
                if (ep == 0) ep0_in(); else fin_envoi(ep);
            } else if ((st & MASK_UIS_TOKEN) == UIS_TOKEN_OUT) {
                if (ep == 0) ep0_out();
                else if (ep == 2 && (st & RB_UIS_TOG_OK)) fl_question_secours(tampon_ep2, R8_USB_RX_LEN);
            }
            R8_USB_INT_FG = RB_UIF_TRANSFER;
        }
        if (R8_USB_INT_ST & RB_UIS_SETUP_ACT) {
            ep0_setup();
            R8_USB_INT_FG = RB_UIF_TRANSFER;
        }
    } else if (fg & RB_UIF_BUS_RST) {
        R8_USB_DEV_AD = 0;
        usb_ctrl_reinitialiser();
        remettre_points();
        R8_USB_INT_FG = RB_UIF_BUS_RST;
    } else if (fg & RB_UIF_SUSPEND) {
        R8_USB_INT_FG = RB_UIF_SUSPEND;
    } else {
        R8_USB_INT_FG = fg;
    }
}
