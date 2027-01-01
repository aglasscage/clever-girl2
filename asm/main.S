// Startup, memory and positions. Uses the system library for memory only.
//
// Functions with C( ) follow the usual calling convention, so tests can call them.

#include "defs.inc"

    .text

// saves what a caller expects back, and leaves size bytes (a multiple of 16) on an aligned stack
.macro ENTER size
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 8 + \size
.endm
.macro EXIT size
    add     rsp, 8 + \size
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.endm

#ifdef __APPLE__
#define MAP_FLAGS 0x1002    // private, anonymous
#else
#define MAP_FLAGS 0x22
#define HUGEPAGE 14
#endif

#ifndef SYSTEM_IN_C
// big_table(rdi = bytes): zeroed memory on a 2 MB boundary, on big pages where the system has them. 0 if
// there isn't any. munmap gives it back
    .p2align 4
    .globl  C(big_table)
C(big_table):
    push    rbx
    push    r12
    push    r13
    add     rdi, 0x1fffff
    and     rdi, ~0x1fffff
    mov     rbx, rdi
    lea     rsi, [rdi + 0x200000]
    xor     edi, edi
    mov     edx, 3                  // read, write
    mov     ecx, MAP_FLAGS
    mov     r8d, -1
    xor     r9d, r9d
    call    C(mmap)
    cmp     rax, -1
    je      3f
    // off with what's in front of the boundary and behind the end
    mov     r13, rax
    lea     r12, [rax + 0x1fffff]
    and     r12, ~0x1fffff
    mov     rdi, rax
    mov     rsi, r12
    sub     rsi, rax
    jz      1f
    call    C(munmap)
1:  lea     rdi, [r12 + rbx]
    lea     rsi, [r13 + 0x200000]
    sub     rsi, r12
    jz      2f
    call    C(munmap)
2:
#ifdef HUGEPAGE
    mov     rdi, r12
    mov     rsi, rbx
    mov     edx, HUGEPAGE
    call    C(madvise)
#endif
    mov     rax, r12
    jmp     4f
3:  xor     eax, eax
4:  pop     r13
    pop     r12
    pop     rbx
    ret
#endif

// startup(): the slider tables, once
    .p2align 4
    .globl  C(startup)
C(startup):
    push    rbx
    mov     edi, 2359296
    call    C(big_table)
    mov     rdi, rax
    call    C(init_sliders)
    call    pick_kernels
    mov     [rip + kernels], rax
    pop     rbx
    ret

// pick_kernels(): the table of the net kernels this cpu gets. KERNEL_KIND decides it at build time, to compare them
    .p2align 4
pick_kernels:
    push    rbx
#ifdef KERNEL_KIND
    mov     eax, KERNEL_KIND
    cmp     eax, 1
    jb      4f
    je      2f
    cmp     eax, 4
    jb      3f
    lea     rax, [rip + C(net_table_z)]
    pop     rbx
    ret
#endif
    xor     eax, eax
    cpuid
    cmp     eax, 7
    jb      4f
    mov     eax, 7
    xor     ecx, ecx
    cpuid
    mov     r8d, ebx
    mov     r9d, ecx
    xor     r10d, r10d
    test    eax, eax
    jz      1f
    mov     eax, 7
    mov     ecx, 1
    cpuid
    mov     r10d, eax
1:  test    r8d, r8d                // avx512vl is the highest bit
    jns     5f
    test    r8d, 1 << 30            // avx512bw
    jz      5f
    test    r9d, 1 << 11            // avx512-vnni
    jz      5f
    xor     ecx, ecx
    xgetbv
    and     eax, 0xe6
    cmp     eax, 0xe6               // the system has to know about those registers too
    jne     5f
    test    r10d, 1 << 4            // with avx-vnni as well it's a zen 5 or a new xeon, and 512 bits at once pay
    jz      3f
    lea     rax, [rip + C(net_table_z)]
    pop     rbx
    ret
3:  lea     rax, [rip + C(net_table_e)]
    pop     rbx
    ret
5:  test    r10d, 1 << 4            // avx-vnni
    jz      4f
2:  lea     rax, [rip + C(net_table_v)]
    pop     rbx
    ret
4:  lea     rax, [rip + C(net_table)]
    pop     rbx
    ret

    .bss
    .p2align 3
kernels:    .quad 0
    .text

// new_thread(): a thread's tables, ready to search
    .p2align 4
    .globl  C(new_thread)
C(new_thread):
    push    rbx
    mov     edi, T_SIZE
    call    C(big_table)
    mov     rbx, rax
    test    rax, rax
    jz      1f
    mov     rdi, rax
    lea     rsi, [rip + C(net_biases)]
    call    C(init_thread)
    mov     rax, [rip + kernels]
    mov     [rbx + T_NET], rax
    lea     rax, [rip + C(net_ft)]
    mov     [rbx + T_FT], rax
1:  mov     rax, rbx
    pop     rbx
    ret

    RODATA
piece_letters:
    .ascii  "PNBRQKpnbrqk"
right_letters:
    .ascii  "KQkq"
    .byte   4, 4, 60, 60            // the king's square
    .byte   7, 0, 63, 56            // the rook's
    .byte   5, 5, 11, 11            // what has to stand there
    .byte   3, 3, 9, 9
    .text

// a number at rsi, stops at the first thing that isn't a digit. eax. uses ecx
    .p2align 4
    .globl  number
number:
    xor     eax, eax
1:  movzx   ecx, byte ptr [rsi]
    sub     ecx, '0'
    cmp     ecx, 9
    ja      2f
    lea     eax, [rax + rax * 4]
    lea     eax, [rcx + rax * 2]
    inc     rsi
    jmp     1b
2:  ret

// past spaces
.macro SKIP_SPACES
1:  cmp     byte ptr [rsi], ' '
    jne     2f
    inc     rsi
    jmp     1b
2:
.endm

// set_fen(rdi = thread, rsi = text): the position into the root's frame. eax = 0 if the search could crash on it:
// bad text, not one king a side, pawns on the back ranks, more pieces than a game can have, the side not to move
// in check. castling and ep that don't fit the pieces are dropped. rsi goes on after the fen, which only our own
// callers use
    .p2align 4
    .globl  C(set_fen)
C(set_fen):
    ENTER   16
    mov     rT, rdi
    lea     rF, [rT + T_FRAMES + FRAME]
    mov     rax, 0x0c0c0c0c0c0c0c0c // NO_PIECE
    lea     rdi, [rF + F_SQ]
    mov     ecx, 8
    cld
    rep stosq
    mov     r12d, 56                // square
    mov     r13d, 56                // where its row starts
    mov     qword ptr [rsp + 8], 0  // how many kings each side has
    SKIP_SPACES
2:  movzx   eax, byte ptr [rsi]
    inc     rsi
    cmp     al, ' '
    jbe     7f
    mov     ecx, r12d
    sub     ecx, r13d               // how far along the row
    cmp     al, '/'
    je      5f
    cmp     ecx, 8
    jae     bad_fen
    lea     ecx, [rax - '1']
    cmp     ecx, 7
    jbe     6f
    lea     r8, [rip + piece_letters]
    xor     edx, edx
3:  cmp     al, [r8 + rdx]
    je      4f
    inc     edx
    cmp     edx, 12
    jb      3b
    jmp     bad_fen
4:  mov     [rF + r12 + F_SQ], dl
    inc     r12d
    xor     eax, eax
    cmp     edx, 5
    sete    al
    add     [rsp + 8], eax
    cmp     edx, 11
    sete    al
    add     [rsp + 12], eax
    jmp     2b
5:  cmp     ecx, 8
    jne     bad_fen
    sub     r13d, 8
    js      bad_fen
    mov     r12d, r13d
    jmp     2b
6:  lea     r12d, [r12 + rcx + 1]
    lea     ecx, [r13 + 8]
    cmp     r12d, ecx
    ja      bad_fen
    jmp     2b
7:  cmp     r12d, 8                 // all eight rows, the last one full
    jne     bad_fen
    test    r13d, r13d
    jnz     bad_fen
    cmp     dword ptr [rsp + 8], 1
    jne     bad_fen
    cmp     dword ptr [rsp + 12], 1
    jne     bad_fen
    // side
    test    al, al
    jz      bad_fen
    SKIP_SPACES
    movzx   eax, byte ptr [rsi]
    xor     r13d, r13d
    cmp     al, 'w'
    je      1f
    cmp     al, 'b'
    jne     bad_fen
    inc     r13d
1:  inc     rsi
    cmp     byte ptr [rsi], ' '
    ja      bad_fen
    // castling, only with the king and that rook still at home
    SKIP_SPACES
    xor     r12d, r12d
    lea     r8, [rip + right_letters]
3:  movzx   eax, byte ptr [rsi]
    cmp     al, ' '
    jbe     5f
    inc     rsi
    xor     edx, edx
4:  cmp     al, [r8 + rdx]
    jne     1f
    movzx   ecx, byte ptr [r8 + rdx + 4]        // its king's square, then its rook's
    movzx   edi, byte ptr [r8 + rdx + 8]
    movzx   ecx, byte ptr [rF + rcx + F_SQ]
    movzx   edi, byte ptr [rF + rdi + F_SQ]
    cmp     cl, [r8 + rdx + 12]
    jne     1f
    cmp     dil, [r8 + rdx + 16]
    jne     1f
    bts     r12d, edx
1:  inc     edx
    cmp     edx, 4
    jb      4b
    jmp     3b
5:  mov     [rF + F_CAST], r12b
    // en passant, only right behind a pawn that just went two squares
    mov     byte ptr [rF + F_EP], NO_SQ
    SKIP_SPACES
    movzx   eax, byte ptr [rsi]
    cmp     al, ' '
    jbe     6f
    movzx   ecx, byte ptr [rsi + 1]
1:  inc     rsi                     // past the word
    cmp     byte ptr [rsi], ' '
    ja      1b
    sub     eax, 'a'
    cmp     eax, 7
    ja      6f
    imul    edx, r13d, -3
    add     edx, '6'
    cmp     ecx, edx
    jne     6f
    lea     edx, [rax + rcx * 8 - '1' * 8]
    mov     ecx, r13d
    shl     ecx, 4
    sub     ecx, 8                  // from there to the pawn
    movsxd  rcx, ecx
    lea     rdi, [rF + rdx + F_SQ]
    cmp     byte ptr [rdi], NO_PIECE
    jne     6f
    mov     r8, rdi
    sub     r8, rcx
    cmp     byte ptr [r8], NO_PIECE
    jne     6f
    imul    eax, r13d, -6
    add     eax, 6                  // the pawn that isn't ours
    cmp     [rdi + rcx], al
    jne     6f
    mov     [rF + F_EP], dl
6:  // the clocks, 0 and 1 if they're missing
    SKIP_SPACES
    call    number
    cmp     eax, 9999
    ja      bad_fen
    mov     [rF + F_HALF], eax
    cmp     byte ptr [rsi], ' '
    ja      9f
    SKIP_SPACES
    movzx   ecx, byte ptr [rsi]
    sub     ecx, '0'
    mov     eax, 1
    cmp     ecx, 9
    ja      1f
    call    number
    cmp     eax, 9999
    ja      bad_fen
    cmp     byte ptr [rsi], ' '
    ja      bad_fen
1:  lea     rcx, [rip + C(shared)]
    mov     [rcx + E_FULLMOVE], eax
    mov     [rcx + E_SIDE], r13d
    mov     [rsp], rsi
    call    fill_frame
    // no pawn on a back rank
    mov     rax, 0xff000000000000ff
    test    [rF + F_BB], rax
    jnz     bad_fen
    // promoted pieces come out of the pawns
    mov     r8, [rF + F_WHITE]
    call    too_many
    ja      bad_fen
    mov     r8, [rF + F_BLACK]
    call    too_many
    ja      bad_fen
    // the side to move could take the king
    mov     eax, r13d
    xor     eax, 1
    call    king_hit
    test    eax, eax
    jnz     bad_fen
    mov     rsi, [rsp]
    mov     eax, 1
    EXIT    16
9:  // a move list right after the ep square is fine too
    cmp     byte ptr [rsi], 'm'
    jne     bad_fen
    mov     eax, 1
    jmp     1b
bad_fen:
    xor     eax, eax
    EXIT    16

// ja if the side with the pieces in r8 has more of them than its pawns allow. uses rax, rcx, rdx, rdi
    .p2align 4
too_many:
    mov     rax, [rF + F_BB]
    and     rax, r8
    popcnt  rax, rax
    mov     ecx, 1
1:  mov     rdx, [rF + rcx * 8 + F_BB]
    and     rdx, r8
    popcnt  rdx, rdx
    sub     edx, 2
    cmp     ecx, 4
    jne     2f
    inc     edx                     // only one queen to start with
2:  xor     edi, edi
    test    edx, edx
    cmovs   edx, edi
    add     eax, edx
    inc     ecx
    cmp     ecx, 5
    jb      1b
    cmp     eax, 8
    ret

// fill_frame(r13d = who moves): the frame at rF from its squares, rights, ep square and clock. ep only stays if
// a pawn can take. uses everything but r13
    .p2align 4
fill_frame:
    xor     eax, eax
    mov     [rF + F_KEY], rax
    mov     [rF + F_PKEY], rax
    mov     [rF + F_NPK], rax
    mov     [rF + F_NPK + 8], rax
    mov     [rF + F_CNT], rax
    mov     [rF + F_DEXT], rax
    mov     ecx, 7
1:  mov     [rF + rcx * 8 + F_BB], rax
    sub     ecx, 1
    jns     1b
    xor     r12d, r12d
2:  movzx   edx, byte ptr [rF + r12 + F_SQ]
    cmp     edx, NO_PIECE
    je      3f
    xor     r8d, r8d
    bts     r8, r12
    xor     ecx, ecx
    lea     r9d, [rdx - 6]
    cmp     edx, 6
    setae   cl                      // color
    cmovb   r9d, edx                // type
    or      [rF + r9 * 8 + F_BB], r8
    or      [rF + rcx * 8 + F_WHITE], r8
    mov     r10d, edx
    shl     r10d, 6
    add     r10d, r12d
    mov     r10, [rT + r10 * 8 + T_K + K_ZOB]
    xor     [rF + F_KEY], r10
    lea     r11, [rF + rcx * 8 + F_NPK]
    lea     rcx, [rF + F_PKEY]
    test    r9d, r9d
    cmovz   r11, rcx
    xor     [r11], r10
    mov     r10, [rT + rdx * 8 + T_K + K_DCNT]
    add     [rF + F_CNT], r10
3:  inc     r12d
    cmp     r12d, 64
    jb      2b
    mov     r8, [rF + F_KEY]
    test    r13d, r13d
    jz      4f
    xor     r8, [rT + T_K + K_ZSIDE]
4:  movzx   eax, byte ptr [rF + F_CAST]
    xor     r8, [rT + rax * 8 + T_K + K_ZCAST]
    movzx   edx, byte ptr [rF + F_EP]
    cmp     edx, NO_SQ
    jae     5f
    // pawns of theirs would attack it from where ours take it
    lea     r9, [rT + T_K + K_PAWNB]
    lea     r10, [rT + T_K + K_PAWNW]
    test    r13d, r13d
    cmovnz  r9, r10
    mov     r9, [r9 + rdx * 8]
    and     r9, [rF + F_BB]
    mov     byte ptr [rF + F_EP], NO_SQ
    test    r9, [rF + r13 * 8 + F_WHITE]
    jz      5f
    mov     [rF + F_EP], dl
    and     edx, 7
    xor     r8, [rT + rdx * 8 + T_K + K_ZEP]
5:  mov     [rF + F_KEY], r8
    mov     [rF + F_SIDE], r13b
    mov     byte ptr [rF + F_MADE], 1
    mov     eax, r13d
    call    king_hit
    mov     [rF + F_CHECKED], al
    ret

// play_move(rdi = thread, esi = one of the root's moves): the root's frame after it. the shared side and move
// number go along
    .p2align 4
    .globl  C(play_move)
C(play_move):
    ENTER   0
    mov     rT, rdi
    lea     rF, [rT + T_FRAMES + FRAME]
    movzx   r13d, byte ptr [rF + F_SIDE]
    mov     r8d, esi
    mov     r9d, esi
    shr     r9d, 6
    shr     esi, 12
    and     r8d, 63                 // to
    and     r9d, 63                 // from
    and     esi, 15                 // flag
    movzx   eax, byte ptr [rF + r9 + F_SQ]
    movzx   ecx, byte ptr [rF + r8 + F_SQ]
    imul    r10d, r13d, 6           // our pawn
    // the clock
    mov     edx, [rF + F_HALF]
    xor     edi, edi
    inc     edx
    cmp     eax, r10d
    cmove   edx, edi
    cmp     ecx, NO_PIECE
    cmovne  edx, edi
    mov     [rF + F_HALF], edx
    movzx   edx, byte ptr [rF + F_CAST]
    and     dl, [rT + r8 + T_K + K_CM]
    and     dl, [rT + r9 + T_K + K_CM]
    mov     [rF + F_CAST], dl
    mov     byte ptr [rF + F_EP], NO_SQ
    mov     byte ptr [rF + r9 + F_SQ], NO_PIECE
    mov     [rF + r8 + F_SQ], al
    cmp     esi, FL_DOUBLE
    jne     1f
    lea     edx, [r8 + r9]
    shr     edx, 1
    mov     [rF + F_EP], dl
1:  cmp     esi, FL_EP
    jne     2f
    mov     edx, r13d
    shl     edx, 4
    lea     edx, [r8 + rdx - 8]
    mov     byte ptr [rF + rdx + F_SQ], NO_PIECE
2:  cmp     esi, FL_CASTLE
    jne     4f
    lea     edx, [r8 + 1]           // h to f
    lea     ecx, [r8 - 1]
    cmp     r8d, r9d
    ja      3f
    lea     edx, [r8 - 2]           // a to d
    lea     ecx, [r8 + 1]
3:  movzx   eax, byte ptr [rF + rdx + F_SQ]
    mov     byte ptr [rF + rdx + F_SQ], NO_PIECE
    mov     [rF + rcx + F_SQ], al
4:  cmp     esi, FL_PROMO
    jb      5f
    lea     edx, [r10 + rsi - FL_PROMO + 1]
    mov     [rF + r8 + F_SQ], dl
5:  lea     rcx, [rip + C(shared)]
    add     [rcx + E_FULLMOVE], r13d
    xor     r13d, 1
    mov     [rcx + E_SIDE], r13d
    call    fill_frame
    EXIT    0

// root_moves(rdi = thread): the legal moves of the position in its first frame, into that frame. eax = how many.
// keeps rbx, rbp, r12 to r15
    .p2align 4
    .globl  root_moves
root_moves:
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    mov     rT, rdi
    lea     rF, [rT + T_FRAMES + FRAME]
    lea     rP, [rT + T_PLY0]
    mov     qword ptr [rF + F_TTD], 0
    cmp     byte ptr [rF + F_SIDE], 0
    jne     1f
    call    gen_0
    jmp     2f
1:  call    gen_1
2:  vzeroupper
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret

// eax = 1 if the king of color eax is attacked on the board at rF. uses everything
    .p2align 4
    .globl  king_hit
king_hit:
    mov     rsi, [rF + rax * 8 + F_WHITE]
    mov     rdi, [rF + F_WHITE]
    or      rdi, [rF + F_BLACK]     // everybody
    mov     r8, rsi
    xor     r8, rdi                 // them
    and     rsi, [rF + F_BB + 40]
    tzcnt   rsi, rsi
    shl     eax, 6
    add     eax, esi
    mov     rcx, [rT + rax * 8 + T_K + K_PAWNW]
    mov     rdx, [rT + rsi * 8 + T_K + K_KNIGHT]
    and     rcx, [rF + F_BB]
    and     rdx, [rF + F_BB + 8]
    or      rcx, rdx
    mov     r9, [rF + F_BB + 16]
    mov     r10, [rF + F_BB + 24]
    or      r9, [rF + F_BB + 32]
    or      r10, [rF + F_BB + 32]
    SLIDER  r12, esi, rdi, 0, rdx, edx
    and     r12, r9
    or      rcx, r12
    SLIDER  r12, esi, rdi, 1, rdx, edx
    and     r12, r10
    or      rcx, r12
    xor     eax, eax
    test    rcx, r8
    setnz   al
    ret

    RODATA
usage_line:
    .asciz  "bench"
    .text

    .p2align 4
    .globl  C(main)
C(main):
    ENTER   16
    mov     r12d, edi
    mov     r13, rsi
    lea     r14, [rip + C(shared)]
    call    C(startup)
    // bench [hash MB] [depth] [threads], anything else listens to a gui
    cmp     r12d, 2
    jl      1f
    mov     rdi, [r13 + 8]
    lea     rsi, [rip + usage_line]
    call    C(strcmp)
    test    eax, eax
    jnz     1f
    mov     dword ptr [rsp], 16
    mov     dword ptr [rsp + 4], 11
    mov     dword ptr [rsp + 8], 1
    mov     ebx, 2
2:  cmp     ebx, r12d
    jge     3f
    cmp     ebx, 5
    jge     3f
    mov     rsi, [r13 + rbx * 8]
    call    number
    mov     [rsp + rbx * 4 - 8], eax
    inc     ebx
    jmp     2b
3:  mov     edi, [rsp]
    mov     esi, [rsp + 4]
    mov     edx, [rsp + 8]
    call    bench
    jmp     4f
1:  call    C(uci_loop)
4:  xor     eax, eax
    EXIT    16
