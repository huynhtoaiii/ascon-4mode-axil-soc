/* Minimal Bare-Metal MicroBlaze Startup (Little-Endian, Base Vectors = 0x00000000) */

    .section .vectors.reset, "ax"
    .align 2
    .global _vector_reset
_vector_reset:
    brai    _start
    nop

    .section .vectors.sw_exception, "ax"
    .align 2
    brai    _halt
    nop

    .section .vectors.interrupt, "ax"
    .align 2
    brai    _halt
    nop

    .section .vectors.hw_exception, "ax"
    .align 2
    brai    _halt
    nop

    .section .text.startup, "ax"
    .align 2
    .global _start
_start:
    /* Set stack pointer to top of 64 KB Local BRAM (0x0000FFF0) */
    addik   r1, r0, _stack_top

    /* Zero-initialize .bss section */
    addik   r5, r0, __bss_start
    addik   r6, r0, __bss_end
_bss_loop:
    cmpu    r7, r6, r5
    blei    r7, _bss_done
    swi     r0, r5, 0
    brid    _bss_loop
    addik   r5, r5, 4

_bss_done:
    /* Call C main() */
    brlid   r15, main
    nop

    .global _halt
_halt:
    bri     _halt
    nop
