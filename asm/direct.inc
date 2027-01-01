// The first layer without ready made columns: the kernels read the weights themselves, the piece where it lands
// added, where it was and what it took taken off. More work a run than one cached column, but nothing of its own
// to keep: with all cores busy a megabyte or two of columns pushes everything else out of the last cache.

#define FT_ROW 131072           // 64 squares of one piece

// net_us(): the raw eval of the position at rF / rP, us to move, in eax. keeps rdx, rsi, rdi, r9 to r11
.macro NET us, them
    .p2align 5
    .globl  net_\us
net_\us:
    mov     [rT + T_HALF + 24], rdx // the kernel brings them back
    mov     [rT + T_HALF + 32], rsi
    cmp     word ptr [rP + P_READY], 0
    jne     50f
    cmp     word ptr [rP + P_READY - P_SIZE], 0
    je      60f
10: mov     eax, [rP + P_WORD - P_SIZE]
    mov     ecx, eax
    shr     ecx, MV_PIDX
    and     ecx, 1023               // piece * 64 + to
    cmp     ecx, NO_PIDX            // no move at all
    je      65f
    mov     r8, [rP + P_OWN]
    mov     dword ptr [rP + P_READY], 0x10001
    mov     [rP + P_ACCP], r8
    test    eax, 0xe000             // en passant, castling, promotions
    jnz     72f
    lea     edx, [rcx - 64 * (6 * \them + 5)]
    cmp     edx, 64
    jb      70f
12: .if \them == 1
    sub     ecx, 384
    .endif
    mov     r8d, [rP + P_VIEW - P_SIZE + 4 * \them]
    mov     r12d, eax
    mov     r13d, eax
    shr     r12d, 6
    xor     r12d, eax
    shr     r13d, MV_CAP
    and     r12d, 63                // from ^ to
    and     r13d, 15
    and     eax, 63
    // the mover's own view, the kernel's second half
    mov     r14d, r8d
    and     r8d, 63
    shr     r14d, 20
    mov     edx, ecx
    imul    r14, r14, 768 * 2048
    xor     edx, r8d
    mov     esi, edx
    add     r14, [rT + T_FT]
    xor     esi, r12d
    shl     rdx, 11
    shl     rsi, 11
    add     rdx, r14
    add     rsi, r14
    mov     [rT + T_HALF], rdx
    mov     [rT + T_HALF + 8], rsi
    xor     esi, esi
    cmp     r13d, 6
    jae     20f
    shl     r13d, 6
    add     r13d, eax               // what's taken * 64 + to
    lea     edx, [r13 + 384]
    xor     edx, r8d
    shl     rdx, 11
    lea     rsi, [r14 + rdx]
    mov     [rT + T_HALF + 16], rsi
    mov     r8d, [rP + P_VIEW - P_SIZE + 4 * \us]
    mov     r14d, r8d
    and     r8d, 63
    shr     r14d, 20
    imul    r14, r14, 768 * 2048
    xor     r13d, r8d
    add     r14, [rT + T_FT]
    shl     r13, 11
    lea     rsi, [r14 + r13]
    jmp     21f
20: mov     [rT + T_HALF + 16], rsi
    mov     r8d, [rP + P_VIEW - P_SIZE + 4 * \us]
    mov     r14d, r8d
    and     r8d, 63
    shr     r14d, 20
    imul    r14, r14, 768 * 2048
    add     r14, [rT + T_FT]
21: add     ecx, 384
    xor     ecx, r8d
    mov     edx, ecx
    xor     edx, r12d
    shl     rcx, 11
    shl     rdx, 11
    add     rcx, r14
    add     rdx, r14
    mov     r8, [rP + P_OWN]
    mov     rax, [rP + P_ACCP - P_SIZE]
25: .if \us == 0
    xor     r14d, r14d
    .else
    add     r8, 2048
    add     rax, 2048
    mov     r14, -4096
    .endif
26: movzx   r12d, byte ptr [rF + F_CNT]
    shl     r12d, 6
    add     r12, [rT + T_NET]
    jmp     [r12 + 8]

50: // nothing left to update
    mov     rax, [rP + P_ACCP]
    mov     word ptr [rP + P_RAN], 1
51: xor     ecx, ecx
    mov     [rT + T_HALF], rcx
    jmp     25b

60: // the parent never needed its own
    push    rdi
    push    r9
    push    r10
    push    r11
    lea     rdi, [rP - P_SIZE]
    call    catch_up
    pop     r11
    pop     r10
    pop     r9
    pop     rdi
    cmp     word ptr [rP + P_READY], 0
    jne     50b
    jmp     10b

65: // after a null move it's the parent's
    mov     rax, [rP + P_ACCP - P_SIZE]
    mov     dword ptr [rP + P_READY], 0x10001
    mov     [rP + P_ACCP], rax
    jmp     51b

70: // a king. as long as it keeps its bucket it's a piece like any other
    mov     edx, eax
    and     edx, 63
    mov     edx, [rT + rdx * 4 + T_K + K_KVX + 256 * \them]
    cmp     edx, [rP + P_VIEW - P_SIZE + 4 * \them]
    je      12b
72: // everything rare
    push    rdi
    push    r9
    push    r10
    push    r11
    mov     [rP + P_FRAME], rF
    cmp     byte ptr [rF + F_MADE], 0
    jne     73f
    call    make_board_\them
73: mov     rdi, rP
    mov     edx, \them
    call    half_of
    mov     [rT + T_HALF], rcx
    mov     [rT + T_HALF + 8], rdx
    mov     [rT + T_HALF + 16], rsi
    push    rax
    mov     rdi, rP
    mov     edx, \us
    call    half_of
    pop     r14
    pop     r11
    pop     r10
    pop     r9
    pop     rdi
    lea     r12, [rax + 2048]
    mov     r8, [rP + P_OWN]
    sub     r14, r12
    add     r8, 2048 * \us
    jmp     26b
.endm

// half_of(rdi = ply entry, edx = view): what a kernel needs for this view of the move that led there. rax the values it
// starts from, rcx the weights to add, rdx the ones to take off, rsi more to take off or 0. rcx is 0 if it had to be
// rebuilt and is done. keeps rdi, uses everything else
    .p2align 4
half_of:
    mov     ecx, [rdi + P_WORD - P_SIZE]
    mov     eax, [rdi + rdx * 4 + P_VIEW - P_SIZE]
    mov     r10d, ecx
    shr     r10d, 22
    and     r10d, 15
    xor     r14d, r14d
    lea     r8d, [r10 - 6]
    cmp     r10d, 6
    setae   r14b                    // who moved
    cmovae  r10d, r8d               // with what type
    cmp     r14d, edx
    jne     1f
    cmp     r10d, 5
    jne     1f
    mov     r8d, edx
    mov     r9d, ecx
    shl     r8d, 6
    and     r9d, 63
    add     r8d, r9d
    mov     r8d, [rT + r8 * 4 + T_K + K_KVX]
    cmp     r8d, eax
    je      1f
    // its king changed buckets
    mov     eax, r8d
    mov     rsi, [rdi + P_FRAME]
    mov     r8d, edx
    push    rdi
    mov     rdi, [rdi + P_OWN]
    shl     r8d, 11
    add     rdi, r8
    push    rdi
    call    rebuild
    pop     rax
    pop     rdi
    xor     ecx, ecx
    xor     edx, edx
    xor     esi, esi
    ret
1:  mov     r8d, eax
    shr     eax, 20
    and     r8d, 63                 // how squares turn
    imul    r9, rax, 768 * 2048
    mov     r11d, 384
    xor     esi, esi
    add     r9, [rT + T_FT]
    cmp     r14d, edx
    cmove   r11d, esi               // the other side's pieces are six rows on
    mov     r12d, ecx
    mov     r13d, ecx
    shl     r10d, 6
    shr     r12d, 12
    shr     r13d, MV_CAP
    and     r12d, 15                // flag
    and     r13d, 15                // type taken
    add     r10d, r11d              // the piece's row
    mov     r14d, ecx
    shr     r14d, 6
    and     ecx, 63                 // to
    and     r14d, 63                // from
    push    rdx
    lea     edx, [r10 + r14]
    xor     edx, r8d
    shl     rdx, 11
    add     rdx, r9
    cmp     r13d, 6
    jae     3f
    // what it takes
    shl     r13d, 6
    lea     esi, [r13 + 384]
    sub     esi, r11d
    mov     r13d, ecx
    cmp     r12d, FL_EP
    jne     2f
    xor     r13d, 8                 // the pawn stands a rank behind
2:  add     esi, r13d
    xor     esi, r8d
    shl     rsi, 11
    add     rsi, r9
3:  cmp     r12d, FL_PROMO
    jb      4f
    lea     r10d, [r12 - FL_PROMO + 1]
    shl     r10d, 6
    add     r10d, r11d
4:  lea     eax, [r10 + rcx]
    xor     eax, r8d
    shl     rax, 11
    add     rax, r9
    cmp     r12d, FL_CASTLE
    je      5f
    mov     rcx, rax
    pop     r8
    mov     rax, [rdi + P_ACCP - P_SIZE]
    shl     r8d, 11
    add     rax, r8
    ret
5:  // the rook goes first, the king then starts from that
    lea     r12d, [rcx + 1]         // h to f
    lea     r13d, [rcx - 1]
    cmp     ecx, r14d
    ja      6f
    lea     r12d, [rcx - 2]         // a to d
    lea     r13d, [rcx + 1]
6:  lea     r12d, [r12 + r11 + 3 * 64]
    lea     r13d, [r13 + r11 + 3 * 64]
    xor     r12d, r8d
    xor     r13d, r8d
    shl     r12, 11
    shl     r13, 11
    pop     r8
    push    rax
    push    rdx
    lea     rcx, [r9 + r13]
    lea     rdx, [r9 + r12]
    shl     r8d, 11
    mov     rax, [rdi + P_ACCP - P_SIZE]
    add     rax, r8
    add     r8, [rdi + P_OWN]
    xor     esi, esi
    push    r8
    call    apply
    pop     rax
    pop     rdx
    pop     rcx
    ret

// apply(rax, rcx, rdx, rsi as half_of leaves them, r8 = where to): the values after the move. uses them and r9
    .p2align 4
apply:
    mov     r9d, 8
    test    rsi, rsi
    jnz     2f
1:  .irp    i, 0, 1, 2, 3, 4, 5, 6, 7
    vmovdqa ymm\i, [rax + 32 * \i]
    vpaddw  ymm\i, ymm\i, [rcx + 32 * \i]
    vpsubw  ymm\i, ymm\i, [rdx + 32 * \i]
    vmovdqa [r8 + 32 * \i], ymm\i
    .endr
    add     rax, 256
    add     rcx, 256
    add     rdx, 256
    add     r8, 256
    dec     r9d
    jnz     1b
    ret
2:  .irp    i, 0, 1, 2, 3, 4, 5, 6, 7
    vmovdqa ymm\i, [rax + 32 * \i]
    vpaddw  ymm\i, ymm\i, [rcx + 32 * \i]
    vpsubw  ymm\i, ymm\i, [rdx + 32 * \i]
    vpsubw  ymm\i, ymm\i, [rsi + 32 * \i]
    vmovdqa [r8 + 32 * \i], ymm\i
    .endr
    add     rax, 256
    add     rcx, 256
    add     rdx, 256
    add     rsi, 256
    add     r8, 256
    dec     r9d
    jnz     2b
    ret

// catch_up(rdi = ply entry): makes that ply's values and whatever is missing before it. every ply on the way
// has been expanded, so its board is there if a king changed buckets. uses everything
    .p2align 4
catch_up:
    sub     rsp, 24
    mov     [rsp], rdi              // where we have to get
1:  cmp     word ptr [rdi + P_READY - P_SIZE], 0
    jne     2f
    sub     rdi, P_SIZE
    jmp     1b
2:  // the parent of the one at rdi is ready
    mov     word ptr [rdi + P_READY], 1
    movzx   eax, word ptr [rdi + P_WORD - P_SIZE + 2]
    and     eax, 1023
    cmp     eax, NO_PIDX
    jne     3f
    mov     rax, [rdi + P_ACCP - P_SIZE]
    mov     [rdi + P_ACCP], rax
    jmp     8f
3:  mov     rax, [rdi + P_OWN]
    mov     [rdi + P_ACCP], rax
    xor     edx, edx
4:  mov     [rsp + 8], edx          // view
    call    half_of
    test    rcx, rcx
    jz      5f
    mov     r8d, [rsp + 8]
    shl     r8d, 11
    add     r8, [rdi + P_OWN]
    call    apply
5:  mov     edx, [rsp + 8]
    inc     edx
    cmp     edx, 2
    jb      4b
8:  cmp     rdi, [rsp]
    lea     rdi, [rdi + P_SIZE]
    jne     2b
    add     rsp, 24
    ret
