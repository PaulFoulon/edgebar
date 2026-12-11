// SPDX-License-Identifier: GPL-3.0-or-later AND Apache-2.0
// WCH CH57x registers used by the open-source firmware.
//
// The register names and addresses come from WCH's CH573SFR.h and core_riscv.h (CH573EVT evaluation kit, Copyright
// (c) Nanjing Qinheng Microelectronics Co., Ltd., Apache-2.0 license: see ../../LICENSE-Apache-2.0.txt), cross-checked
// against the accesses the original touch panel firmware actually makes (disassembly, read only).
// Every register marked ✅ was seen used at this address by the original firmware.
// Checked on 9 Dec 2026: the 78 definitions in this file are identical to CH573SFR.h (CH573EVT kit v2.6),
// and the interrupt controller addresses (IENR 0xE000E100, IRER 0xE000E180) to core_riscv.h of the same kit.
#pragma once
#include <stdint.h>

#define R8(a)   (*(volatile uint8_t  *)(a))
#define R16(a)  (*(volatile uint16_t *)(a))
#define R32(a)  (*(volatile uint32_t *)(a))

// ---------- system (0x40001000) ----------
#define R16_CLK_SYS_CFG       R16(0x40001008)   // ✅ system clock
#define R8_HFCK_PWR_CTRL      R8(0x4000100A)    // ✅ bit 4: PLL powered
#define R16_PIN_ANALOG_IE     R16(0x4000101A)   // ✅ USB pins
#define R8_SAFE_ACCESS_SIG    R8(0x40001040)    // ✅ 0x57 then 0xA8: protected access; 0: close again
#define R8_RST_WDOG_CTRL      R8(0x40001046)    // ✅ bit 0: software reset
#define R8_WDOG_COUNT         R8(0x40001043)
#define R8_PLL_CONFIG         R8(0x4000104B)    // ✅
#define R8_FLASH_CFG          R8(0x40001807)    // ✅ flash wait states for the clock speed

#define RB_CLK_PLL_PON        0x10
#define RB_SOFTWARE_RESET     0x01
#define RB_WDOG_RST_EN        0x02
#define RB_PIN_USB_IE         0x80
#define RB_PIN_USB_DP_PU      0x40

// ---------- port A ----------
#define R16_PA_INT_EN         R16(0x40001090)   // ✅
#define R16_PA_INT_MODE       R16(0x40001094)   // ✅ 1 = edge, 0 = level
#define R16_PA_INT_IF         R16(0x4000109C)   // ✅ write 1 to clear
#define R32_PA_DIR            R32(0x400010A0)   // ✅ 1 = output
#define R32_PA_PIN            R32(0x400010A4)   //    pin levels
#define R32_PA_OUT            R32(0x400010A8)   // ✅ set to 1
#define R32_PA_CLR            R32(0x400010AC)   // ✅ set to 0
#define R32_PA_PU             R32(0x400010B0)   // ✅ pull-up
#define R32_PA_PD_DRV         R32(0x400010B4)   // ✅ input: pull-down; output: 20 mA

// ---------- USB (0x40008000) ----------
#define R8_USB_CTRL           R8(0x40008000)    // ✅
#define R8_UDEV_CTRL          R8(0x40008001)    // ✅
#define R8_USB_INT_EN         R8(0x40008002)
#define R8_USB_DEV_AD         R8(0x40008003)    // ✅
#define R8_USB_INT_FG         R8(0x40008006)    // ✅
#define R8_USB_INT_ST         R8(0x40008007)    // ✅
#define R8_USB_RX_LEN         R8(0x40008008)    // ✅
#define R8_UEP4_1_MOD         R8(0x4000800C)    // ✅
#define R8_UEP2_3_MOD         R8(0x4000800D)    // ✅
#define R16_UEP0_DMA          R16(0x40008010)   // ✅
#define R16_UEP1_DMA          R16(0x40008014)   // ✅
#define R16_UEP2_DMA          R16(0x40008018)   // ✅
#define R16_UEP3_DMA          R16(0x4000801C)   // ✅
#define R8_UEP0_T_LEN         R8(0x40008020)    // ✅
#define R8_UEP0_CTRL          R8(0x40008022)    // ✅
#define R8_UEP1_T_LEN         R8(0x40008024)    // ✅
#define R8_UEP1_CTRL          R8(0x40008026)    // ✅
#define R8_UEP2_T_LEN         R8(0x40008028)    // ✅
#define R8_UEP2_CTRL          R8(0x4000802A)    // ✅
#define R8_UEP3_T_LEN         R8(0x4000802C)    // ✅
#define R8_UEP3_CTRL          R8(0x4000802E)    // ✅

#define RB_UC_DMA_EN          0x01
#define RB_UC_CLR_ALL         0x02
#define RB_UC_RESET_SIE       0x04
#define RB_UC_INT_BUSY        0x08
#define RB_UC_DEV_PU_EN       0x20
#define RB_UD_PORT_EN         0x01
#define RB_UD_PD_DIS          0x80
#define RB_UIE_BUS_RST        0x01
#define RB_UIE_TRANSFER       0x02
#define RB_UIE_SUSPEND        0x04
#define RB_UIF_BUS_RST        0x01
#define RB_UIF_TRANSFER       0x02
#define RB_UIF_SUSPEND        0x04
#define MASK_UIS_TOKEN        0x30
#define MASK_UIS_ENDP         0x0F
#define UIS_TOKEN_OUT         0x00
#define UIS_TOKEN_IN          0x20
#define RB_UIS_TOG_OK         0x40
#define RB_UIS_SETUP_ACT      0x80
#define RB_UDA_GP_BIT         0x80
#define MASK_UEP_T_RES        0x03
#define UEP_T_RES_ACK         0x00
#define UEP_T_RES_NAK         0x02
#define UEP_T_RES_STALL       0x03
#define MASK_UEP_R_RES        0x0C
#define UEP_R_RES_ACK         0x00
#define UEP_R_RES_NAK         0x08
#define UEP_R_RES_STALL       0x0C
#define RB_UEP_AUTO_TOG       0x10
#define RB_UEP_T_TOG          0x40
#define RB_UEP_R_TOG          0x80
#define RB_UEP1_TX_EN         0x40
#define RB_UEP2_TX_EN         0x04
#define RB_UEP2_RX_EN         0x08
#define RB_UEP3_TX_EN         0x40

// ---------- timer 0 (automatic return to the bootloader for trial images) ----------
#define R8_TMR0_CTRL_MOD      R8(0x40002000)
#define R8_TMR0_INTER_EN      R8(0x40002002)
#define R8_TMR0_INT_FLAG      R8(0x40002006)    //    write 1 to clear
#define R32_TMR0_COUNT        R32(0x40002008)   //    current count, read only
#define R32_TMR0_CNT_END      R32(0x4000200C)   //    26 bits
#define RB_TMR_ALL_CLEAR      0x02
#define RB_TMR_COUNT_EN       0x04
#define RB_TMR_IE_CYC_END     0x01
#define RB_TMR_IF_CYC_END     0x01

// ---------- interrupt controller (PFIC) ----------
#define R32_PFIC_ISR0         R32(0xE000E000)   //    enable state of interrupts 0–31 (read)
#define R32_PFIC_ISR1         R32(0xE000E004)   //    same for 32–63
#define R32_PFIC_IENR0        R32(0xE000E100)   // ✅ enable (one bit per interrupt, 0–31)
#define R32_PFIC_IENR1        R32(0xE000E104)
#define R32_PFIC_IRER0        R32(0xE000E180)   // ✅ disable
#define R32_PFIC_IRER1        R32(0xE000E184)
#define IRQ_TMR0              16
#define IRQ_GPIO_A            17                // ✅ (bit 17, seen in the original firmware)
#define IRQ_USB               22
