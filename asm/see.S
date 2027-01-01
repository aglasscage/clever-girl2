// Static exchange check: does the move win at least edx once the captures on its square play out, cheapest
// piece first, either side free to stop. eax = move. eax = 1 or 0 on return. The node's attack maps answer
// most calls without looking at a single line.
//
// Uses every register but rT, rF, rP.

#include "defs.inc"

    .text

// one side takes with its cheapest piece, mine is 1 for whoever made the move. r8d is how short the side that just took is if that piece is lost
// for nothing, r12 who is left around the square, r11 the blockers, r9 the square
.macro TAKE side, other, mine, next
    mov     r10, [rF + \side]
    and     r10, r12
    .if \mine
    jz      80f
    .else
    jz      81f
    .endif
    mov     rax, [rF + F_BB]
    and     rax, r10
    jnz     11f
    mov     rax, [rF + F_BB + 8]
    and     rax, r10
    jnz     12f
    mov     rax, [rF + F_BB + 16]
    and     rax, r10
    jnz     13f
    mov     rax, [rF + F_BB + 24]
    and     rax, r10
    jnz     14f
    mov     rax, [rF + F_BB + 32]
    and     rax, r10
    jnz     15f
    // only the king left, it can't take into another attacker
    test    r12, [rF + \other]
    .if \mine
    jnz     80f
    .else
    jnz     81f
    .endif
    mov     rax, r10
    SWING   \mine, 0
    jmp     20f
15: SWING   \mine, 900
20: BLSI    rax, rax                // take the lowest one off the board
    xor     r11, rax
    SLIDER  rax, r9d, r11, 0, rcx, ecx
    and     rax, rsi
    or      r12, rax
    jmp     21f
14: SWING   \mine, 500
    BLSI    rax, rax
    xor     r11, rax
21: SLIDER  rax, r9d, r11, 1, rcx, ecx
    and     rax, rdi
    jmp     22f
12: SWING   \mine, 300
    BLSI    rax, rax
    xor     r11, rax
    and     r12, r11
    jmp     \next
11: SWING   \mine, 100
    jmp     16f
13: SWING   \mine, 300
16: BLSI    rax, rax
    xor     r11, rax
    SLIDER  rax, r9d, r11, 0, rcx, ecx
    and     rax, rsi
22: or      r12, rax
    and     r12, r11
    jmp     \next
.endm

// that piece is worth v: the other side's turn to be short. done as soon as the answer can't change
.macro SWING mine, v
    neg     r8d
    add     r8d, \v
    .if \mine
    jle     81f
    .else
    jl      80f
    .endif
.endm

    .p2align 5
    .globl  see_0, see_1, see_rest
see_0:                                  // whose move it is doesn't matter, the frame says who's who
see_1:
    mov     ecx, eax
    mov     r8d, eax
    mov     r9d, eax
    mov     r10d, eax
    shr     ecx, MV_CAP
    shr     r8d, 22
    shr     r10d, 6
    and     ecx, 15
    and     r8d, 15
    and     r9d, 63                 // to
    and     r10d, 63                // from
    mov     ecx, [rT + rcx * 4 + T_K + K_TAKEN]
    mov     r8d, [rT + r8 * 4 + T_K + K_VALS]
    test    eax, 0xe000
    jnz     50f                     // en passant and up

    sub     ecx, edx                // best case nothing takes back
    js      80f
    sub     r8d, ecx                // worst case the piece is lost for nothing
    jle     81f

    // nothing of theirs hits the square, and leaving uncovers nothing of theirs either
    mov     rax, [rF + F_AT]
    mov     rcx, [rF + F_SL]
    bt      rax, r9
    jc      1f
    bt      rcx, r10
    jnc     81f
1:  // their cheapest attacker is known to cost no more than this, and that's already enough for them
    mov     rax, [rF + F_RA]
    mov     rcx, [rF + F_MA]
    mov     rdx, [rF + F_PA]
    mov     esi, 0x7fffffff
    mov     edi, 500
    bt      rax, r9
    cmovc   esi, edi
    mov     edi, 300
    bt      rcx, r9
    cmovc   esi, edi
    mov     edi, 100
    bt      rdx, r9
    cmovc   esi, edi
    cmp     r8d, esi
    jg      80f
see_rest:                               // from here on for captures being scored: r8d short, r9 to, r10 from
    mov     r11, [rF + F_OCC]
    btr     r11, r10                // blockers once it has moved

40: // everybody around the square
    mov     rsi, [rF + F_BB + 16]
    mov     rdi, [rF + F_BB + 24]
    mov     rax, [rF + F_BB + 32]
    or      rsi, rax                // bishops and queens
    or      rdi, rax                // rooks and queens
    SLIDER  r12, r9d, r11, 0, rcx, ecx
    SLIDER  r13, r9d, r11, 1, rcx, ecx
    and     r12, rsi
    and     r13, rdi
    or      r12, r13
    mov     rax, [rT + r9 * 8 + T_K + K_KNIGHT]
    mov     rcx, [rT + r9 * 8 + T_K + K_KING]
    and     rax, [rF + F_BB + 8]
    and     rcx, [rF + F_BB + 40]
    or      r12, rax
    or      r12, rcx
    mov     rax, [rT + r9 * 8 + T_K + K_PAWNW]
    mov     rcx, [rT + r9 * 8 + T_K + K_PAWNB]
    and     rax, [rF + F_BLACK]
    and     rcx, [rF + F_WHITE]
    or      rax, rcx
    and     rax, [rF + F_BB]
    or      r12, rax
    and     r12, r11

60: TAKE    F_THEM, F_US, 0, 70f
70: TAKE    F_US, F_THEM, 1, 60b

80: xor     eax, eax
    ret
81: mov     eax, 1
    ret

50: mov     esi, eax
    shr     esi, 12
    and     esi, 15
    cmp     esi, FL_CASTLE
    jb      52f
    jne     51f
    test    edx, edx
    jg      80b
    jmp     81b
51: // promotion: what stands there afterwards is the new piece
    mov     r8d, [rT + rsi * 4 + T_K + K_VALS - 4 * (FL_PROMO - 1)]
    mov     r11, [rF + F_OCC]
    btr     r11, r10
    jmp     53f
52: // en passant: the pawn taken isn't on the square
    mov     r11, [rF + F_OCC]
    btr     r11, r10
    mov     eax, r9d
    xor     eax, 8
    btr     r11, rax
53: sub     ecx, edx
    js      80b
    sub     r8d, ecx
    jle     81b
    jmp     40b
