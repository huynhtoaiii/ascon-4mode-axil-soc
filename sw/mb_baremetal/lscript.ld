/* Linker Script for MicroBlaze 64 KB Local BRAM (0x0000_0000 .. 0x0000_FFFF) */
ENTRY(_vector_reset)

MEMORY
{
    BRAM (rwx) : ORIGIN = 0x00000000, LENGTH = 0x00010000
}

SECTIONS
{
    .vectors.reset 0x00000000 : {
        KEEP(*(.vectors.reset))
    } > BRAM

    .vectors.sw_exception 0x00000008 : {
        KEEP(*(.vectors.sw_exception))
    } > BRAM

    .vectors.interrupt 0x00000010 : {
        KEEP(*(.vectors.interrupt))
    } > BRAM

    .vectors.hw_exception 0x00000020 : {
        KEEP(*(.vectors.hw_exception))
    } > BRAM

    .text 0x00000050 : {
        *(.text.startup)
        *(.text)
        *(.text.*)
    } > BRAM

    .rodata : ALIGN(4) {
        *(.rodata)
        *(.rodata.*)
    } > BRAM

    .data : ALIGN(4) {
        *(.data)
        *(.data.*)
    } > BRAM

    .bss : ALIGN(4) {
        __bss_start = .;
        *(.bss)
        *(.bss.*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > BRAM

    _stack_top = 0x0000FFF0;
}
