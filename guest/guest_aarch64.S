/* NakedWebTransport — NakedHyper Guest ABI v1 Entry Stub (AArch64 EL1) */
.section .text._start, "ax"
.global _start
.type _start, %function
_start:
    cbnz x1, 1f
    ldr  x1, =0x00400000
1:
    mov  x2, #0
loop:
    add  x2, x2, #1
    str  x2, [x1]
    yield
    b    loop
.size _start, . - _start

.section .rodata
.asciz "NakedWebTransport-GuestABI-v1-aarch64"
