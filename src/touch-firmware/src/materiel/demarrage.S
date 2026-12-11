/* SPDX-License-Identifier: GPL-3.0-or-later
 * Start-up of the open-source firmware.
 *
 * The IAP bootloader (0x0000–0x0FFF) starts the application by jumping to 0x1000: a jump to _demarrage is placed there.
 * Same layout as the original firmware and as the "behind a bootloader" programs of the WCH kit (observed, not
 * copied): the interrupt table and the handlers live in RAM (section .highcode, copied at start-up), mtvec in
 * vectored mode (bit 0 = 1), then "mret" to main in machine mode.
 */
    .section .entree, "ax"
    .option push
    .option norvc                    /* 4-byte jump (jal), whatever the distance */
    .globl _entree
_entree:
    j _demarrage
    .option pop

/* Interrupt table: one jump instruction per entry (vectored mode). Copied to RAM at the start of .highcode. */
    .section .vecteurs, "ax"
    .option push
    .option norvc
    .align 2
    .globl _vecteurs
_vecteurs:
    .rept 16
    j interruption_inconnue          /* 0–15: exceptions and system interrupts */
    .endr
    j interruption_tmr0              /* 16: timer 0 (automatic return of trial images) */
    j interruption_gpio_a            /* 17: port A (PA15, "frame ready") */
    .rept 4
    j interruption_inconnue          /* 18–21 */
    .endr
    j interruption_usb               /* 22: USB */
    .rept 17
    j interruption_inconnue          /* 23–39 */
    .endr
    .option pop

    .section .text.demarrage, "ax"
    .globl _demarrage
_demarrage:
    csrci mstatus, 8                 /* MIE to 0 from the very first instruction */
    /* Then disable every interrupt at the controller (PFIC), whatever state the bootloader left.
       The program enables them one by one (USB, timer, PA15) when it is ready. */
    li t0, 0xE000E180                /* IRER0 */
    li t1, -1
    sw t1, 0(t0)
    sw t1, 4(t0)                     /* IRER1 */
    .option push
    .option norelax
    la gp, __global_pointer$
    .option pop
    la sp, _pile_haut

    /* .highcode (table + handlers): flash → RAM */
    la a0, _highcode_lma
    la a1, _highcode_debut
    la a2, _highcode_fin
1:  bgeu a1, a2, 2f
    lw t0, 0(a0)
    sw t0, 0(a1)
    addi a0, a0, 4
    addi a1, a1, 4
    j 1b
2:
    /* .data: flash → RAM */
    la a0, _data_lma
    la a1, _data_debut
    la a2, _data_fin
3:  bgeu a1, a2, 4f
    lw t0, 0(a0)
    sw t0, 0(a1)
    addi a0, a0, 4
    addi a1, a1, 4
    j 3b
4:
    /* .bss to zero */
    la a0, _bss_debut
    la a1, _bss_fin
5:  bgeu a0, a1, 6f
    sw zero, 0(a0)
    addi a0, a0, 4
    j 5b
6:
    /* Interrupt table first, interrupts afterwards. */
    la t0, _vecteurs
    ori t0, t0, 1                    /* vectored mode */
    csrw mtvec, t0
    /* main must run in MACHINE MODE. The bootloader starts us with a plain jump, after its own "mret": the MPP
       field of mstatus then selects user mode, and an "mret" that did not set it would run main in user mode.
       That is why every program of the WCH kit meant to run behind a bootloader (IAP/APP, USB_IAP…) writes
       0x1888 instead of 0x88.
       MIE stays 0 until the "mret", which sets it to 1 (MPIE); the PFIC keeps every interrupt disabled. */
    li t0, 0x8                       /* MIE */
    csrc mstatus, t0
    li t0, 0x1880                    /* MPP = machine (0x1800) | MPIE (0x80) */
    csrs mstatus, t0
    la t0, main
    csrw mepc, t0
    mret
