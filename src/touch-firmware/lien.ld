/* SPDX-License-Identifier: GPL-3.0-or-later
 * Memory map of the open-source firmware (WCH CH57x of the touch panel).
 *   0x00000000–0x00000FFF: IAP bootloader, NEVER rewritten
 *   0x00001000           : start of the application (the bootloader jumps there), as in the original firmware
 *   RAM 0x20003800–0x20007FFF (18 KB): the same range the original firmware uses (initial stack at 0x20008000,
 *   data copied from 0x20003800)
 */
MEMORY
{
    FLASH (rx)  : ORIGIN = 0x00001000, LENGTH = 0x3F000
    RAM   (rwx) : ORIGIN = 0x20003800, LENGTH = 18K
}

ENTRY(_entree)

SECTIONS
{
    .entree : { KEEP(*(.entree)) } > FLASH

    .highcode : ALIGN(4)
    {
        _highcode_debut = .;
        KEEP(*(.vecteurs))
        *(.highcode*)
        . = ALIGN(4);
        _highcode_fin = .;
    } > RAM AT > FLASH
    _highcode_lma = LOADADDR(.highcode);

    .text : ALIGN(4)
    {
        *(.text.demarrage)
        *(.text*)
        . = ALIGN(4);
    } > FLASH

    /* Constants kept apart: they are not executable, and the instruction check in build.sh does not read them
       as code. */
    .rodata : ALIGN(4)
    {
        *(.rodata*)
        *(.srodata*)
        . = ALIGN(4);
    } > FLASH

    .data : ALIGN(4)
    {
        _data_debut = .;
        *(.data*)
        *(.sdata*)
        . = ALIGN(4);
        _data_fin = .;
    } > RAM AT > FLASH
    _data_lma = LOADADDR(.data);

    .bss (NOLOAD) : ALIGN(4)
    {
        _bss_debut = .;
        *(.bss*)
        *(.sbss*)
        *(COMMON)
        . = ALIGN(4);
        _bss_fin = .;
    } > RAM

    PROVIDE(__global_pointer$ = _data_debut + 0x800);
    _pile_haut = ORIGIN(RAM) + LENGTH(RAM);

    ASSERT(_entree == 0x1000, "the entry point must be at 0x1000, where the IAP bootloader jumps")
    ASSERT(_vecteurs == ORIGIN(RAM), "the interrupt table must be at the start of RAM (aligned)")
    /* Stack: from _bss_fin to _pile_haut. On 9 Dec 2026, ≈ 13.7 KB free, largest frame 224 bytes. */
    ASSERT(_bss_fin <= _pile_haut - 4096, "less than 4 KB of free RAM for the stack")
}
