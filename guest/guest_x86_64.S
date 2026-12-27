/* NakedWebTransport — NakedHyper Guest ABI v1 Entry Stub (x86-64 AMD-V SVM) */
.section .text._start, "ax"
.global _start
.type _start, @function
_start:
    test %rsi, %rsi
    jnz  1f
    mov  $0x00400000, %rsi
1:
    xor  %rax, %rax
loop:
    inc  %rax
    mov  %rax, (%rsi)
    pause
    jmp  loop
.size _start, . - _start

.section .rodata
.asciz "NakedWebTransport-GuestABI-v1-x86_64"
