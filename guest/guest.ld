/* NakedHyper Guest ABI v1 Linker Script (NakedWebTransport) */
ENTRY(_start)
SECTIONS
{
    . = 0x00200000;
    .text : ALIGN(4096) {
        *(.text._start)
        *(.text*)
    }
    .rodata : ALIGN(4096) {
        *(.rodata*)
    }
    . = 0x00400000;
    .data : ALIGN(4096) {
        *(.data*)
    }
    .bss : ALIGN(4096) {
        *(.bss*)
        *(COMMON)
    }
}
