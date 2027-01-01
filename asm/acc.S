// The net's first layer: brought up to date only when an eval asks for it.
//
// A ply remembers the move that led to it, not its values. net_ hands the eval kernel for this many pieces the
// parent's values and the weights the move needs, "this piece lands here, it was there, it took that", and the kernel
// makes the new values and the eval in one pass.

#include "defs.inc"

    .text

#include "direct.inc"

// rebuild(eax = view code, rsi = frame with the board, rdi = where to, edx = view): one view's half from the
// last one made for this king bucket, with whatever changed since. uses everything
    .p2align 4
rebuild:
    sub     rsp, 648                // up to 40 addresses of columns to add, and as many to take off
    mov     [rsp + 640], rdi
    mov     r8d, eax
    mov     r10d, eax
    shr     r8d, 20
    and     r10d, 63                // how squares turn
    and     r8d, 15
    imul    r9d, r8d, 768 * COL
    and     eax, 1
    lea     r8d, [rax + r8 * 2]     // bucket and mirror
    mov     eax, edx
    shl     eax, 5
    add     r8d, eax
    imul    r8d, r8d, FINNY_SIZE
    lea     r8, [rT + r8 + T_FINNY] // the entry
    add     r9, [rT + T_FT]         // the bucket's weights
    // which squares have changed since it was made
    vmovdqa ymm0, [rsi + F_SQ]
    vmovdqa ymm1, [rsi + F_SQ + 32]
    vpcmpeqb ymm2, ymm0, [r8 + 2048]
    vpcmpeqb ymm3, ymm1, [r8 + 2080]
    vpmovmskb eax, ymm2
    vpmovmskb ecx, ymm3
    shl     rcx, 32
    or      rax, rcx
    lea     r13, [rip + view_rows]
    shl     edx, 6
    add     r13, rdx
    mov     r11, rsp                // columns to add
    lea     r12, [rsp + 320]        // to take off
    not     rax
    test    rax, rax
    jz      2f
1:  tzcnt   rdx, rax
    BLSR    rax, rax
    movzx   ecx, byte ptr [rsi + rdx + F_SQ]    // what stands there now
    movzx   r14d, byte ptr [r8 + rdx + 2048]    // and what did
    xor     edx, r10d
    shl     edx, 11
    add     rdx, r9
    mov     edi, [r13 + rcx * 4]
    add     rdi, rdx
    mov     [r11], rdi
    lea     rdi, [r11 + 8]
    cmp     ecx, NO_PIECE
    cmovne  r11, rdi
    mov     edi, [r13 + r14 * 4]
    add     rdi, rdx
    mov     [r12], rdi
    lea     rdi, [r12 + 8]
    cmp     r14d, NO_PIECE
    cmovne  r12, rdi
    test    rax, rax
    jnz     1b
2:  vmovdqa [r8 + 2048], ymm0
    vmovdqa [r8 + 2080], ymm1

    // one to add and one to take off at a time, zeros if there's more of the other. half a kilobyte stays in
    // registers while all of them go by
    lea     r13, [rip + no_column]
    lea     rax, [rsp + 320]
    mov     rcx, r12
    mov     r9, r11
    sub     rcx, rax
    sub     r9, rsp
    mov     r10, rcx
    sub     r10, r9                 // how many bytes more there are to take off
    cmp     r9, rcx
    cmovb   r9, rcx                 // the end
    add     r10, 32
    cmp     r10, 64
    ja      9f
    vmovq   xmm0, r13
    vpbroadcastq ymm0, xmm0
    vmovdqu [r11], ymm0
    vmovdqu [r12], ymm0
3:  mov     rdi, [rsp + 640]
    xor     r13d, r13d
4:  .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    vmovdqa ymm\i, [r8 + 32 * \i]
    .endr
    xor     ecx, ecx
    test    r9d, r9d
    jz      6f
5:  mov     rax, [rsp + rcx]
    mov     rdx, [rsp + rcx + 320]
    add     ecx, 8
    add     rax, r13
    add     rdx, r13
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    vpaddw  ymm\i, ymm\i, [rax + 32 * \i]
    vpsubw  ymm\i, ymm\i, [rdx + 32 * \i]
    .endr
    cmp     ecx, r9d
    jb      5b
6:  .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    vmovdqa [r8 + 32 * \i], ymm\i
    vmovdqa [rdi + 32 * \i], ymm\i
    .endr
    add     r8, 512
    add     rdi, 512
    add     r13d, 512
    cmp     r13d, 2048
    jb      4b
    add     rsp, 648
    ret
9:  // rare: another game's position
    lea     rcx, [rsp + r9]
91: cmp     r11, rcx
    jae     92f
    mov     [r11], r13
    add     r11, 8
    jmp     91b
92: add     rcx, 320
93: cmp     r12, rcx
    jae     3b
    mov     [r12], r13
    add     r12, 8
    jmp     93b

// make_board_us(): the board at rF from its parent's, us having moved. uses rax, rcx, r8, r12 to r14
.macro MAKE_BOARD us, them
    .p2align 4
    .globl  make_board_\us
make_board_\us:
    mov     rax, [rP + P_FRAME - P_SIZE]
    mov     ecx, [rP + P_WORD - P_SIZE]
    vmovdqa ymm0, [rax + F_BB]
    vmovdqa ymm1, [rax + F_BB + 32]
    vmovdqa ymm2, [rax + F_SQ]
    vmovdqa ymm3, [rax + F_SQ + 32]
    vmovdqa [rF + F_BB], ymm0
    vmovdqa [rF + F_BB + 32], ymm1
    vmovdqa [rF + F_SQ], ymm2
    vmovdqa [rF + F_SQ + 32], ymm3
    mov     byte ptr [rF + F_MADE], 1
    mov     r8d, ecx
    shr     r8d, 22
    and     r8d, 15                 // piece
    cmp     r8d, 12
    je      9f                      // a null move
    mov     r12d, ecx
    mov     r13d, ecx
    and     r12d, 63                // to
    shr     r13d, 6
    xor     eax, eax
    and     r13d, 63                // from
    bts     rax, r12
    mov     r14, rax
    bts     r14, r13
    // the piece by color and by type, and on the squares
    xor     [rF + F_WHITE + 8 * \us], r14
    xor     [rF + r8 * 8 + F_BB - 48 * \us], r14
    mov     byte ptr [rF + r13 + F_SQ], NO_PIECE
    mov     [rF + r12 + F_SQ], r8b
    mov     r14d, ecx
    shr     r14d, 12
    and     r14d, 15
    cmp     r14d, FL_EP
    jae     2f
    test    ecx, ecx
    js      9f
1:  // what stood there goes
    shr     ecx, MV_CAP
    and     ecx, 15
    xor     [rF + F_WHITE + 8 * \them], rax
    xor     [rF + rcx * 8 + F_BB], rax
9:  ret
2:  je      4f
    cmp     r14d, FL_CASTLE
    je      5f
    // promotion: the pawn that arrived is something else
    sub     r14d, FL_PROMO - 1
    xor     [rF + F_BB], rax
    xor     [rF + r14 * 8 + F_BB], rax
    add     r14d, 6 * \us
    mov     [rF + r12 + F_SQ], r14b
    mov     r8d, ecx
    shr     r8d, MV_CAP
    and     r8d, 15
    cmp     r8d, 12 - 6 * \them
    jne     1b
    ret
4:  // en passant: the pawn is one square behind
    .if \us == 0
    sub     r12d, 8
    .else
    add     r12d, 8
    .endif
    xor     eax, eax
    bts     rax, r12
    mov     byte ptr [rF + r12 + F_SQ], NO_PIECE
    jmp     1b
5:  // castling: h to f or a to d
    lea     r8d, [r12 + 1]          // rook from
    lea     r14d, [r12 - 1]         // rook to
    cmp     r12d, r13d
    ja      6f
    lea     r8d, [r12 - 2]
    lea     r14d, [r12 + 1]
6:  mov     byte ptr [rF + r8 + F_SQ], NO_PIECE
    mov     byte ptr [rF + r14 + F_SQ], 6 * \us + 3
    xor     eax, eax
    bts     rax, r8
    bts     rax, r14
    xor     [rF + F_BB + 24], rax
    xor     [rF + F_WHITE + 8 * \us], rax
    ret
.endm

    MAKE_BOARD 0, 1
    MAKE_BOARD 1, 0
    NET     0, 1
    NET     1, 0

// root_values(): the first ply's values from the board in rF
    .p2align 4
    .globl  root_values
root_values:
    xor     edx, edx
1:  push    rdx
    mov     rax, [rF + rdx * 8 + F_WHITE]
    and     rax, [rF + F_BB + 40]
    tzcnt   rax, rax
    mov     ecx, edx
    shl     ecx, 6
    add     eax, ecx
    mov     eax, [rT + rax * 4 + T_K + K_KVX]
    mov     rsi, rF
    mov     rdi, [rP + P_OWN]
    shl     ecx, 5
    add     rdi, rcx
    call    rebuild
    pop     rdx
    inc     edx
    cmp     edx, 2
    jb      1b
    mov     rax, [rP + P_OWN]
    mov     dword ptr [rP + P_READY], 0x10001
    mov     [rP + P_ACCP], rax
    ret

    RODATA
    .p2align 6
view_rows:                              // [2][16] u32: where a piece's columns start for a view, its own side first
    .irp    p, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
    .long   \p * 64 * COL
    .endr
    .long   0, 0, 0, 0
    .irp    p, 6, 7, 8, 9, 10, 11, 0, 1, 2, 3, 4, 5
    .long   \p * 64 * COL
    .endr
    .long   0, 0, 0, 0
no_column:
    .space  COL
