// The constant tables (made by tools/consts.py), the slider attack tables and a thread's tables. Runs once,
// nothing here is in a hurry. These are called from outside with the usual system v convention.

#include "defs.inc"

    RODATA
    .p2align 6
    .globl  C(net_consts)
C(net_consts):
    .incbin "gen/consts.bin"

    .data
    .p2align 3
#ifdef PEXT
slider_base:                            // for bishops, then rooks: half the address of the square's sets
    .space  128 * 8
#else
slider_base:
    .quad   0
#endif

    .text

// init_sliders(rdi = 2.25 MB of memory): what every bishop and rook attacks for every set of blockers. bishops
// take 512 slots a square, rooks 4096
    .p2align 4
    .globl  C(init_sliders)
C(init_sliders):
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
#ifndef PEXT
    mov     [rip + slider_base], rdi
#endif
    lea     rbp, [rip + C(net_consts)]
    xor     ebx, ebx                // kind * 64 + square
1:  mov     r8d, ebx
    shl     r8d, 5
    mov     r12, [rbp + r8 + K_MAGIC]
    mov     r13, [rbp + r8 + K_MAGIC + 8]
    mov     ecx, ebx
    and     ecx, 63
    mov     r9d, ecx
    shl     r9d, 9
    lea     r9, [rbp + r9 + K_BETWEEN]
    shl     ecx, 5
    mov     r10, [rbp + rcx + K_LINES]
    or      r10, [rbp + rcx + K_LINES + 8]
    mov     r14d, 55
    cmp     ebx, 64
    jb      2f
    mov     r10, [rbp + rcx + K_LINES + 16]
    or      r10, [rbp + rcx + K_LINES + 24]
    mov     r14d, 52
2:
#ifdef PEXT
    lea     rcx, [rip + slider_base]
    mov     rax, rdi
    shr     rax, 1
    mov     [rcx + rbx * 8], rax
#endif
    xor     r11, r11                // blockers
3:  // everything on its lines with no blocker in between
    mov     rax, r10
    xor     r15, r15
4:  bsf     rcx, rax
    test    [r9 + rcx * 8], r11
    jnz     5f
    bts     r15, rcx
5:  lea     rdx, [rax - 1]
    and     rax, rdx
    jnz     4b
#ifdef PEXT
    // one bit for each square of the lines. blockers come in the order of their index
    mov     rax, r10
    xor     edx, edx
    mov     r8d, 1
6:  bsf     rcx, rax
    bt      r15, rcx
    mov     ecx, 0
    cmovc   ecx, r8d
    or      edx, ecx
    add     r8d, r8d
    lea     rcx, [rax - 1]
    and     rax, rcx
    jnz     6b
    mov     [rdi], dx
    add     rdi, 2
#else
    mov     rax, r11
    imul    rax, r13
    mov     ecx, r14d
    shr     rax, cl
    mov     [rdi + rax * 8], r15
#endif
    sub     r11, r12
    and     r11, r12
    jnz     3b
#ifndef PEXT
    mov     eax, 512 * 8
    mov     ecx, 4096 * 8
    cmp     ebx, 64
    cmovae  eax, ecx
    add     rdi, rax
#endif
    inc     ebx
    cmp     ebx, 128
    jb      1b
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret

#if defined(PEXT) && defined(NOBMI)
// both take the mask at the top of the stack, the value above it, and leave the result there. flags don't survive
    .globl  soft_pext, soft_pdep
soft_pext:
    push    rax
    push    rcx
    push    rdx
    push    rbx
    mov     rax, [rsp + 40]
    mov     rdx, [rsp + 48]
    xor     ebx, ebx
    mov     ecx, 1
1:  test    rax, rax
    jz      3f
    push    rax
    neg     rax
    and     rax, [rsp]              // lowest square of the mask
    test    rdx, rax
    jz      2f
    or      rbx, rcx
2:  add     rcx, rcx
    pop     rax
    push    rcx
    lea     rcx, [rax - 1]
    and     rax, rcx
    pop     rcx
    jmp     1b
3:  mov     [rsp + 48], rbx
    pop     rbx
    pop     rdx
    pop     rcx
    pop     rax
    ret
soft_pdep:
    push    rax
    push    rcx
    push    rdx
    push    rbx
    mov     rax, [rsp + 40]
    mov     rdx, [rsp + 48]
    xor     ebx, ebx
1:  test    rax, rax
    jz      3f
    mov     rcx, rax
    neg     rcx
    and     rcx, rax
    test    edx, 1
    jz      2f
    or      rbx, rcx
2:  shr     rdx, 1
    xor     rax, rcx
    jmp     1b
3:  mov     [rsp + 48], rbx
    pop     rbx
    pop     rdx
    pop     rcx
    pop     rax
    ret
#endif

// init_thread(rdi = zeroed memory for a thread's tables, rsi = the net's biases)
    .p2align 4
    .globl  C(init_thread)
C(init_thread):
    push    rdi
    push    rsi
    mov     [rdi + T_LEARNED], rdi
    // the constants, with this run's slider tables
    lea     rsi, [rip + C(net_consts)]
    lea     rdi, [rdi + T_K]
    mov     ecx, K_SIZE / 8
    cld
    rep movsq
    mov     rdi, [rsp + 8]
#ifdef PEXT
    lea     rsi, [rdi + T_K + K_LINES]
    lea     rdx, [rip + slider_base]
    xor     ecx, ecx
1:  mov     rax, [rsi]
    or      rax, [rsi + 8]
    mov     [rdi + T_K + K_MAGIC + 8], rax
    mov     rax, [rsi + 16]
    or      rax, [rsi + 24]
    mov     [rdi + T_K + K_MAGIC + 2048 + 8], rax
    mov     rax, [rdx + rcx * 8]
    mov     [rdi + T_K + K_MAGIC + 16], rax
    mov     rax, [rdx + rcx * 8 + 512]
    mov     [rdi + T_K + K_MAGIC + 2048 + 16], rax
    add     rsi, 32
    add     rdi, 32
    inc     ecx
    cmp     ecx, 64
    jb      1b
#else
    lea     rdi, [rdi + T_K + K_MAGIC + 16]
    mov     rax, [rip + slider_base]
    mov     ecx, 64
1:  mov     [rdi], rax
    add     rax, 512 * 8
    add     rdi, 32
    dec     ecx
    jnz     1b
    mov     ecx, 64
2:  mov     [rdi], rax
    add     rax, 4096 * 8
    add     rdi, 32
    dec     ecx
    jnz     2b
#endif
    pop     rsi
    pop     rdi

    // ply entries, 8 before the root so looking 4 plies back needs no test
    lea     r8, [rdi + T_ACC - 8 * 4096]
    lea     r9, [rdi + T_PLYROOM]
    lea     r10, [rdi + T_KEYS + 504 * 8]   // the root's key is always number 512
    mov     ecx, 144
3:  mov     dword ptr [r9 + P_WORD], NO_PIDX << MV_PIDX
    mov     dword ptr [r9 + P_EVAL], -INF
    mov     [r9 + P_KEYP], r10
    mov     [r9 + P_ACCP], r8
    mov     [r9 + P_OWN], r8
    add     r10, 8
    add     r8, 4096
    add     r9, P_SIZE
    dec     ecx
    jnz     3b

    // the rebuild cache starts from empty boards, which are just the biases
    lea     r9, [rdi + T_FINNY]
    mov     edx, 64
4:  xor     ecx, ecx
5:  vmovdqu ymm0, [rsi + rcx]
    vmovdqa [r9 + rcx], ymm0
    add     ecx, 32
    cmp     ecx, 2048
    jb      5b
    mov     rcx, 0x0101010101010101 * NO_PIECE
    vmovq   xmm0, rcx
    vpbroadcastq ymm0, xmm0
    vmovdqa [r9 + 2048], ymm0
    vmovdqa [r9 + 2080], ymm0
    add     r9, FINNY_SIZE
    dec     edx
    jnz     4b
    vzeroupper
    ret
