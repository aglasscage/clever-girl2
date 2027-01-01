// The search: the original's rules and numbers, node for node.
//
// Every node has a frame (its position, its move list and whatever it needs to remember) and a ply entry (what
// its neighbours look at). The parent works out the child's keys and counts, starts its hash line loading and
// calls it. Most nodes never need more: they find their answer in the table or the eval and go back. Only a
// node that looks at moves gets a board. Nothing is saved or restored around a call.
//
// zw_ is a zero window, zx_ the same with one move left out, pv_ an open window, qz_ and qp_ the quiescence
// search with a zero and an open window. One copy of each per color.

#include "defs.inc"

    RODATA
    .p2align 5
blank_keys:
    .long   0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000
own_slot:
    .long   -1000

#ifdef __APPLE__
    .comm   C(shared), E_SIZE, 6
#elif defined(_WIN32)
    .bss
    .globl  C(shared)
    .p2align 6
C(shared):
    .zero   E_SIZE
#else
    .comm   C(shared), E_SIZE, 64
#endif

    .text

// a node is entered with these, and hands its score back in eax
#define eA edi          // alpha
#define eD esi          // depth
#define eFL edx         // 1 a cutoff is expected here, 2 a null move is allowed
#define eB ecx          // beta, only on the pv
// while it looks itself up
#define eDATA r10       // its hash entry, 0 for none
#define eSLOT r11       // where its eval goes
#define eCORR r9d       // what the correction tables say

.macro PLY r
    mov     \r, wP
    shr     \r, 6
    and     \r, 511
    sub     \r, 129
.endm

.macro LEAVE
    sub     rF, FRAME
    sub     rP, P_SIZE
    ret
.endm

.macro COUNT_NODE n
    dec     dword ptr [rT + T_LEFT]
    jz      L\n\()_tick
.endm

// tracing build: one record per counted node, to find the first one that differs from the original
.macro NOTE open, ex, quiet
#ifdef TRACE
    push    rax
    push    r8
    mov     rax, [rT + T_TRACE]
    mov     r8, [rF + F_KEY]
    mov     [rax], r8
    mov     [rax + 8], eA
    mov     [rax + 12], eD
    .if \open
    mov     r8d, [rF + F_BETA]
    .else
    lea     r8d, [rdi + 1]
    .endif
    mov     [rax + 16], r8d
    PLY     r8d
    mov     [rax + 20], r8d
    .if \quiet
    mov     r8d, 8
    .else
    lea     r8d, [rdx + (\ex << 2)]
    .endif
    mov     [rax + 24], r8d
    add     rax, 32
    mov     [rT + T_TRACE], rax
    pop     r8
    pop     rax
#endif
.endm

// its entry among the four of its line, if there. keys are stored mixed with their data, so one that another
// thread was half done with doesn't look like anybody's. uses rax, rcx, r8, r9, r12, r13
.macro PROBE
    mov     rax, [rF + F_KEY]
    mov     rcx, [rF + F_LINE]
    xor     r10d, r10d
    PROBE_ONE 0, r8, r9
    PROBE_ONE 16, r12, r13
    PROBE_ONE 32, r8, r9
    PROBE_ONE 48, r12, r13
.endm
.macro PROBE_ONE at, data, key
    mov     \data, [rcx + \at + 8]
    mov     \key, [rcx + \at]
    xor     \key, \data
    cmp     \key, rax
    cmove   eDATA, \data
.endm

// the stored score in r, 32 bits
.macro HASH_SCORE r64, r32, r16
    mov     \r64, eDATA
    shr     \r64, 16
    movsx   \r32, \r16
.endm

// is this score a mate, or nearly
.macro IF_MATE r, t, label
    lea     \t, [\r + MATE_BOUND - 1]
    cmp     \t, 2 * (MATE_BOUND - 1)
    ja      \label
.endm

// can the stored score in eax answer for a zero window: its bound has to say it's on that side
.macro IF_ANSWER label
    mov     rcx, eDATA
    xor     r8d, r8d
    shr     rcx, 40
    cmp     eax, eA
    setg    r8b
    inc     r8d
    test    ecx, r8d
    jnz     \label
.endm

// over 512 toward zero
.macro OVER_512 r, t
    mov     \t, \r
    shr     \t, 23
    add     \r, \t
    sar     \r, 9
.endm

// what the correction tables add to this position's eval, in r9d. uses rax, rcx, r8, r12 to r14
.macro CORRECTION us, n
    mov     rax, [rF + F_NPK]
    mov     rcx, [rF + F_NPK + 8]
    mov     r8d, eax
    mov     r12d, ecx
    shr     r8d, 20
    shr     r12d, 20
    and     r8d, 2047
    and     r12d, 2047
    mov     r8, [rT + r8 * 8 + T_MEMO]
    mov     r12, [rT + r12 * 8 + T_MEMO + 16384]    // each color its own half
    xor     rax, r8
    xor     rcx, r12
    or      rax, rcx
    test    rax, -16384
    jnz     L\n\()_memo
    movzx   ecx, word ptr [rP + P_WORD - P_SIZE + 2]
    movzx   eax, word ptr [rP + P_WORD - 2 * P_SIZE + 2]
    mov     r13d, [rF + F_PKEY]
    and     r8d, 16383
    and     r12d, 16383
    and     ecx, 1023
    and     eax, 1023
    and     r13d, 16383
    shl     ecx, 10
    mov     r14, [rT + T_LEARNED]
    movsx   r8d, word ptr [r14 + r8 * 2 + T_PCORR + 65536 * \us]
    add     ecx, eax
    movsx   r12d, word ptr [r14 + r12 * 2 + T_PCORR + 65536 * \us + 32768]
    movsx   r9d, word ptr [r14 + r13 * 2 + T_CORR + 32768 * \us]
    movsx   ecx, word ptr [r14 + rcx * 2 + T_PAIR + T_PAIRSIDE * \us]
    add     r8d, r12d
    imul    r9d, r9d, 17
    imul    r8d, r8d, 12
    imul    ecx, ecx, 14
    OVER_512 r9d, eax
    OVER_512 r8d, eax
    OVER_512 ecx, eax
    add     r9d, r8d
    add     r9d, ecx
.endm

// eax = static eval of this node, from the eval kept next to its hash line or from the net
.macro EVALUATE us, n
L\n\()_look:
    CORRECTION \us, \n
    mov     rax, [rF + F_KEY]
#ifdef EVALS_APART
    mov     eSLOT, rax
    and     eSLOT, EVAL_SLOTS - 1
    shl     eSLOT, 3
    add     eSLOT, [rT + T_EVALBASE]
#else
    mov     rcx, [rF + F_LINE]
    mov     r8, rax
    rol     r8, 1
    and     r8d, 7
    lea     eSLOT, [rcx + r8 * 8 + 64]
#endif
    mov     rcx, [eSLOT]
    xor     rax, rcx
    movsx   ecx, cx
    shr     rax, 16
    mov     eax, ecx
    jz      L\n\()_raw
    call    net_\us
    movsx   ecx, ax
    cmp     ecx, eax
    jne     L\n\()_raw              // one that doesn't fit isn't kept
    mov     rcx, [rF + F_KEY]
    mov     cx, ax
    mov     [eSLOT], rcx
L\n\()_raw:
    mov     [rF + F_RAW], eax
    add     eax, eCORR
    cmp     byte ptr [rF + F_CNT + 1], 0
    je      L\n\()_pawnless         // somebody has no pawns left
    cmp     byte ptr [rF + F_CNT + 2], 0
    je      L\n\()_pawnless
L\n\()_scale:
    // the closer the fifty move rule the less any advantage is worth: times 214 - clock over 214, toward zero
    mov     ecx, [rF + F_HALF]
    mov     r8d, 100
    cmp     ecx, r8d
    cmova   ecx, r8d
    mov     r8d, 214
    sub     r8d, ecx
    imul    eax, r8d
    cdqe
    imul    rax, rax, 20069942
    mov     r8, rax
    shr     r8, 63
    sar     rax, 32
    mov     ecx, MATE_BOUND - 1
    add     eax, r8d
    cmp     eax, ecx
    cmovg   eax, ecx
    neg     ecx
    cmp     eax, ecx
    cmovl   eax, ecx
.endm

.macro EVALUATE_ODDS us, n
L\n\()_memo:
    call    memo_\us
    jmp     L\n\()_look
L\n\()_pawnless:
    call    pawnless_\us
    jmp     L\n\()_scale
.endm

// a searched score beats the eval in eax where its bound says which side it errs on. deep 1 wants one from
// a real search. uses rcx, r8, r12
.macro HASH_BEATS out, n, deep
    HASH_SCORE rcx, ecx, cx
    IF_MATE rcx, r8d, L\n\()_beats_mate
L\n\()_beats:
    mov     r8, eDATA
    shr     r8, 32
    .if \deep
    xor     r12d, r12d
    test    r8b, r8b
    cmovz   r8d, r12d
    .else
    xor     r12d, r12d
    .endif
    shr     r8d, 8
    cmp     ecx, eax
    setg    r12b
    inc     r12d
    .ifnc \out,eax
    mov     \out, eax
    .endif
    test    r8d, r12d
    cmovnz  \out, ecx
L\n\()_beaten:
.endm

.macro HASH_BEATS_ODDS out, n
L\n\()_beats_mate:
    call    from_tt
    IF_MATE rcx, r8d, 1f
    jmp     L\n\()_beats
1:
    .ifnc \out,eax
    mov     \out, eax
    .endif
    jmp     L\n\()_beaten
.endm

// the best move from list position r8 on: eax the move, edx its score. the one whose place it takes goes
// where it was. uses rcx, r9
// wide 1: for lists with quiet moves, 48 keys in any case. there are blank ones behind the last. how long the
// list is can't be guessed well
.macro PICK_AT none, wide
    mov     ecx, r8d
    mov     r9d, [rF + F_SCAN]
    and     ecx, -8
    lea     r9, [rF + r9 * 4 + F_KEYS]
    lea     rcx, [rF + rcx * 4 + F_KEYS]
    vmovdqa ymm0, [rcx]
    .if \wide
    vmovdqa ymm1, [rcx + 32]
    vpmaxsd ymm0, ymm0, [rcx + 64]
    vpmaxsd ymm1, ymm1, [rcx + 96]
    vpmaxsd ymm0, ymm0, [rcx + 128]
    vpmaxsd ymm1, ymm1, [rcx + 160]
    add     rcx, 192
    vpmaxsd ymm0, ymm0, ymm1
    .else
    vpmaxsd ymm0, ymm0, [rcx + 32]
    add     rcx, 64
    .endif
    cmp     rcx, r9
    jae     2f
1:  vpmaxsd ymm0, ymm0, [rcx]
    add     rcx, 32
    cmp     rcx, r9
    jb      1b
2:  vextracti128 xmm1, ymm0, 1
    vpmaxsd xmm0, xmm0, xmm1
    vpshufd xmm1, xmm0, 0x4e
    vpmaxsd xmm0, xmm0, xmm1
    vpshufd xmm1, xmm0, 0xb1
    vpmaxsd xmm0, xmm0, xmm1
    vmovd   edx, xmm0
    cmp     edx, 0x800000ff         // blanked ones may have a position in their low byte
    jle     \none
    mov     r9d, edx
    not     r9d
    movzx   r9d, r9b                // where it is
    mov     eax, [rF + r9 * 4 + F_WORDS]
    mov     ecx, [rF + r8 * 4 + F_WORDS]
    mov     [rF + r9 * 4 + F_WORDS], ecx
    mov     ecx, [rF + r8 * 4 + F_KEYS]
    and     ecx, 0xffffff00
    movzx   r12d, dl
    or      ecx, r12d
    mov     [rF + r9 * 4 + F_KEYS], ecx
    mov     dword ptr [rF + r8 * 4 + F_KEYS], 0x80000000
    sar     edx, 8
.endm

// the next move to look at, maybe picked already
.macro PICK n, i, none, wide
    mov     eax, [rF + F_NEXTW]
    test    eax, eax
    jz      L\n\()_pick
    mov     dword ptr [rF + F_NEXTW], 0
    mov     edx, [rF + F_NEXTS]
    test    eax, 1 << 30
    jnz     \none
    jmp     L\n\()_picked
L\n\()_pick:
    .if \wide == 2
    cmp     dword ptr [rF + F_LATE], 0
    jne     L\n\()_late
L\n\()_whole:
    .endif
    mov     r8d, [rF + \i]
    PICK_AT \none, \wide
L\n\()_picked:
    mov     [rP + P_WORD], eax
.endm

// while the child's hash line is on its way: pick the move after this one and send for its line too
// the hash line behind the move in eax. uses rax, rcx, r8, r9
.macro NEXT_LINE them
    mov     ecx, eax
    mov     r8d, eax
    mov     r9d, eax
    shr     ecx, MV_PIDX
    shr     r8d, 6
    shr     r9d, MV_CAP
    and     eax, 63
    and     ecx, 1023
    and     r8d, 63
    and     r9d, 15
    .if \them
    add     r9d, 6
    .endif
    sub     r8d, eax
    shl     r9d, 6
    add     r8d, ecx
    add     r9d, eax
    mov     rax, [rT + rcx * 8 + T_K + K_ZOB]
    xor     rax, [rT + r8 * 8 + T_K + K_ZOB]
    xor     rax, [rT + r9 * 8 + T_K + K_ZOB]
    xor     rax, [rF + F_BASEKEY]
    FETCH_LINE rax, r8
.endm

.macro NEXT_COLUMNS them
.endm
.macro PICK_AHEAD n, i, them, wide
    .if \wide == 2
    cmp     dword ptr [rF + F_LATE], 0
    jne     L\n\()_ahead          // no list yet
    .endif
    mov     r8d, [rF + \i]
    inc     r8d
    PICK_AT L\n\()_last, \wide
    mov     [rF + F_NEXTW], eax
    mov     [rF + F_NEXTS], edx
    NEXT_LINE \them
    NEXT_COLUMNS \them
    jmp     L\n\()_ahead
L\n\()_last:
    mov     dword ptr [rF + F_NEXTW], 1 << 30
L\n\()_ahead:
.endm

// starts loading the hash line for the key in r, which becomes its address
.macro FETCH_LINE r, spare
#ifdef EVALS_APART
    mov     \spare, \r
    and     \r, [rT + T_TTMASK]
    and     \spare, EVAL_SLOTS - 1
    shl     \r, 4
    shl     \spare, 3
    add     \r, [rT + T_TTBASE]
    add     \spare, [rT + T_EVALBASE]
    prefetcht0 [\r]
    prefetcht0 [\spare]
#else
    and     \r, [rT + T_TTMASK]
    shl     \r, 5
    add     \r, [rT + T_TTBASE]
    prefetcht0 [\r]
    prefetcht0 [\r + 64]
#endif
.endm

// the hash move as the list would have it, in eax. uses rcx, rdx, r8 to r10
.macro HASH_WORD them
    movzx   eax, word ptr [rF + F_TTD]
    mov     ecx, eax
    mov     edx, eax
    mov     r9d, eax
    shr     ecx, 6
    and     edx, 63
    and     ecx, 63
    shr     r9d, 12
    movzx   ecx, byte ptr [rF + rcx + F_SQ]     // piece
    movzx   r8d, byte ptr [rF + rdx + F_SQ]     // what it takes
    shl     ecx, 6
    xor     r10d, r10d
    add     ecx, edx
    shl     ecx, MV_PIDX
    or      eax, ecx
    lea     ecx, [r8 - 6 * \them]
    cmp     r9d, FL_EP
    cmove   ecx, r10d
    shl     ecx, MV_CAP
    or      eax, ecx
    cmp     r8d, NO_PIECE
    mov     ecx, 11                 // no flag, a double step or castling: those are quiet
    sete    r10b
    bt      ecx, r9d
    setc    cl
    and     r10b, cl
    shl     r10d, 31
    or      eax, r10d
.endm

// the hash move is nearly always first. generating moves takes long enough to have its child's line here by
// then. a guess is fine: castling, en passant and so on fetch a line nobody needs
.macro HASH_MOVE_LINE
    movzx   eax, word ptr [rF + F_TTD]
    test    eax, eax
    jz      1f
    mov     ecx, eax
    shr     ecx, 6
    and     eax, 63
    and     ecx, 63
    movzx   r8d, byte ptr [rF + rcx + F_SQ]     // piece
    movzx   r9d, byte ptr [rF + rax + F_SQ]     // what it takes, row 12 is zeros
    shl     r8d, 6
    shl     r9d, 6
    add     ecx, r8d
    add     r8d, eax
    add     r9d, eax
    mov     rax, [rF + F_KEY]
    xor     rax, [rT + T_K + K_ZSIDE]
    xor     rax, [rT + rcx * 8 + T_K + K_ZOB]
    xor     rax, [rT + r8 * 8 + T_K + K_ZOB]
    xor     rax, [rT + r9 * 8 + T_K + K_ZOB]
    FETCH_LINE rax, r8
1:
.endm

// fills in the child of the move in eax and gets its hash line on the way. uses everything
.macro CHILD n, us, them, search
    test    eax, 0xe000
    jnz     L\n\()_odd              // en passant and up
    mov     r8d, eax
    mov     r9d, eax
    mov     r10d, eax
    mov     r11d, eax
    and     r8d, 63                 // to
    shr     r9d, 6
    shr     r10d, MV_CAP
    shr     r11d, MV_PIDX
    and     r9d, 63                 // from
    and     r10d, 15
    and     r11d, 1023
    .if \them
    add     r10d, 6                 // code of what it takes, 12 for nothing
    .endif
    mov     r12, [rT + r11 * 8 + T_K + K_ZOB]
    shr     eax, 22
    sub     r11d, r8d
    mov     ecx, r10d
    add     r11d, r9d
    shl     ecx, 6
    and     eax, 15                 // piece
    add     ecx, r8d
    xor     r12, [rT + r11 * 8 + T_K + K_ZOB]   // the piece moved
    mov     r13, [rT + rcx * 8 + T_K + K_ZOB]   // the piece taken, 0 if none
    mov     r14, [rF + F_BASEKEY]
    xor     r14, r12
    xor     r14, r13
    // pawns go into one key, the rest into their color's
    xor     edx, edx
    mov     rsi, r12
    mov     rdi, r13
    cmp     eax, 6 * \us
    cmovne  rsi, rdx
    cmp     r10d, 6 * \them
    cmovne  rdi, rdx
    xor     r12, rsi
    xor     r13, rdi
    xor     rsi, rdi
    xor     rsi, [rF + F_PKEY]
    xor     r12, [rF + F_NPK + 8 * \us]
    xor     r13, [rF + F_NPK + 8 * \them]
    mov     [rF + FRAME + F_PKEY], rsi
    mov     [rF + FRAME + F_NPK + 8 * \us], r12
    mov     [rF + FRAME + F_NPK + 8 * \them], r13
    mov     rsi, [rF + F_CNT]
    sub     rsi, [rT + r10 * 8 + T_K + K_DCNT]
    mov     [rF + FRAME + F_CNT], rsi
    // the clock, back to 0 on captures and pawn moves
    mov     ecx, [rF + F_HALF]
    inc     ecx
    cmp     r10d, NO_PIECE
    cmovne  ecx, edx
    cmp     eax, 6 * \us
    cmove   ecx, edx
    movzx   r13d, byte ptr [rF + F_CAST]
    xor     edi, edi
    bts     rdi, r8
    mov     rsi, rdi
    bts     rsi, r9
    test    rsi, [rF + F_RIGHTS]
    jnz     L\n\()_rights
L\n\()_rights_done:
    mov     r11d, NO_SQ
    test    dword ptr [rP + P_WORD], FL_DOUBLE << 12
    jnz     L\n\()_double
L\n\()_double_done:
    // does it give check
    mov     r12, [rF + F_DB]
    test    rdi, [rF + rax * 8 + F_CS - 48 * \us]
    setnz   dl
    bt      r12, r9
    jc      L\n\()_uncovers
L\n\()_uncovers_done:
    shl     edx, 8
    or      edx, r11d
    shl     edx, 8
    or      edx, r13d
    shl     rdx, 32
    or      rcx, rdx
    mov     [rF + FRAME + F_HALF], rcx
    mov     [rF + FRAME + F_KEY], r14
    .if \search
    mov     rax, [rP + P_SIZE + P_KEYP]
    mov     ecx, [rF + F_DEXT]
    mov     [rax], r14
    mov     [rF + FRAME + F_DEXT], rcx          // no move left out
    .endif
    FETCH_LINE r14, rax
    mov     [rF + FRAME + F_LINE], r14
    mov     dword ptr [rP + P_SIZE + P_READY], 0
L\n\()_made:
.endm

.macro CHILD_ODDS n, us, them
L\n\()_rights:
    movzx   r12d, byte ptr [rT + r8 + T_K + K_CM]
    xor     r14, [rT + r13 * 8 + T_K + K_ZCAST]
    and     r12b, [rT + r9 + T_K + K_CM]
    and     r13d, r12d
    xor     r14, [rT + r13 * 8 + T_K + K_ZCAST]
    jmp     L\n\()_rights_done
L\n\()_double:  // an ep square only if one of their pawns can take there
    lea     r12d, [r8 + r9]
    shr     r12d, 1
    mov     rsi, [rT + r12 * 8 + T_K + K_PAWNW + 512 * \us]
    and     rsi, [rF + F_BB]
    test    rsi, [rF + F_WHITE + 8 * \them]
    jz      L\n\()_double_done
    mov     r11d, r12d
    and     r12d, 7
    xor     r14, [rT + r12 * 8 + T_K + K_ZEP]
    jmp     L\n\()_double_done
L\n\()_uncovers: // unless it stays on the line
    movzx   r12d, byte ptr [rF + F_EKSQ]
    shl     r12d, 9
    add     r12, rT
    test    rdi, [r12 + r9 * 8 + T_K + K_LINE]
    mov     r12d, 1
    cmovz   edx, r12d
    jmp     L\n\()_uncovers_done
L\n\()_odd:
    call    odd_child_\us
    jmp     L\n\()_made
.endm

// ---------------------------------------------------------------- quiescence
.macro QS n, us, them, open
    .p2align 6
    .globl  \n
\n:
    add     rF, FRAME
    add     rP, P_SIZE
    .if \open
    mov     [rF + F_BETA], eB
    .endif
L\n\()_in:
    COUNT_NODE \n
L\n\()_ticked:
    NOTE    \open, 0, 1
    test    wP, 1 << 14
    jnz     L\n\()_deepest
    PROBE
    .if \open == 0
    // any stored result went at least this deep
    HASH_SCORE rax, eax, ax
    IF_MATE rax, ecx, L\n\()_cut_mate
L\n\()_cut:
    IF_ANSWER L\n\()_out
    .endif
    cmp     byte ptr [rF + F_CHECKED], 0
    jne     L\n\()_checked
    cmp     byte ptr [rF + F_CNT + 3 + \us], 0
    je      L\n\()_no_pieces
L\n\()_eval:
    EVALUATE \us, \n
L\n\()_stand:
    // doing nothing is at least this good
    HASH_BEATS eax, \n, 0
    .if \open
    cmp     eax, [rF + F_BETA]
    jge     L\n\()_out
    mov     [rF + F_OLDALPHA], eA
    cmp     eax, eA
    cmovg   eA, eax
    .else
    cmp     eax, eA
    jg      L\n\()_out
    .endif
    mov     [rF + F_QALPHA], eA
    mov     [rF + F_QBEST], eax
    mov     [rF + F_TTD], eDATA
    mov     dword ptr [rF + F_BESTMV], 0
    cmp     byte ptr [rF + F_MADE], 0
    jne     1f
    call    make_board_\them
1:  call    caps_\us
    test    eax, eax
    jz      L\n\()_store
    mov     dword ptr [rF + F_QI], 0
    mov     dword ptr [rF + F_NEXTW], 0
L\n\()_next:
    PICK    \n, F_QI, L\n\()_store, 0
    cmp     edx, 1000000
    je      L\n\()_hash
    test    edx, edx
    js      L\n\()_store            // this one loses material, so do the rest
L\n\()_play:
    CHILD   \n, \us, \them, 0
    PICK_AHEAD \n, F_QI, \them, 0
    cmp     dword ptr [rF + F_QI], 0
    jne     1f
    EAGER   \them
1:
    QUIET_CALL \them, \open, L\n\()_narrow, L\n\()_back
L\n\()_back:
    neg     eax
    cmp     eax, [rF + F_QBEST]
    jle     L\n\()_worse
    mov     ecx, [rP + P_WORD]
    mov     [rF + F_QBEST], eax
    mov     [rF + F_BESTMV], ecx
    cmp     eax, [rF + F_QALPHA]
    jg      L\n\()_better
L\n\()_worse:
    inc     dword ptr [rF + F_QI]
    jmp     L\n\()_next
L\n\()_better:
    .if \open
    mov     [rF + F_QALPHA], eax
    cmp     eax, [rF + F_BETA]
    jl      L\n\()_worse
    .endif
L\n\()_store:
    mov     eax, [rF + F_QBEST]
    .if \open
    mov     r8d, 1
    mov     ecx, 3
    cmp     eax, [rF + F_OLDALPHA]
    cmovg   r8d, ecx
    mov     ecx, 2
    cmp     eax, [rF + F_BETA]
    cmovge  r8d, ecx
    .else
    xor     r8d, r8d
    cmp     eax, [rF + F_QALPHA]
    setg    r8b
    inc     r8d
    .endif
    mov     ecx, [rF + F_BESTMV]
    xor     edx, edx
    call    tt_put
    mov     eax, [rF + F_QBEST]
L\n\()_out:
    LEAVE

L\n\()_hash:    // a hash move that loses material won't help either
    xor     edx, edx
    call    see_\us
    test    eax, eax
    jz      L\n\()_worse
    mov     eax, [rP + P_WORD]
    jmp     L\n\()_play
    .if \open == 0
L\n\()_cut_mate:
    mov     ecx, eax
    call    from_tt
    mov     eax, ecx
    jmp     L\n\()_cut
    .endif
L\n\()_tick:
    call    tick
    jmp     L\n\()_ticked
L\n\()_deepest:
    call    net_\us
    LEAVE

    // only king and pawns, being stalemated is a real possibility
L\n\()_no_pieces:
    call    stuck_\us
    test    eax, eax
    jz      L\n\()_eval
    xor     eax, eax
    LEAVE

    // in check every way out has to be looked at, there's no standing pat
L\n\()_checked:
    .if \open
    mov     [rF + F_OLDALPHA], eA
    .endif
    mov     [rF + F_QALPHA], eA
    mov     dword ptr [rF + F_QBEST], -INF
    mov     [rF + F_TTD], eDATA
    mov     dword ptr [rF + F_BESTMV], 0
    cmp     byte ptr [rF + F_MADE], 0
    jne     1f
    call    make_board_\them
1:  call    gen_\us
    test    eax, eax
    jz      L\n\()_mated
    mov     dword ptr [rF + F_QI], 0
    mov     dword ptr [rF + F_NEXTW], 0
L\n\()_enext:
    PICK    \n\()e, F_QI, L\n\()_store, 0
    // once something doesn't get mated the quiet ones can wait
    test    eax, eax
    jns     L\n\()_eplay
    cmp     dword ptr [rF + F_QBEST], -MATE_BOUND
    jg      L\n\()_eworse
L\n\()_eplay:
    CHILD   \n\()e, \us, \them, 0
    QUIET_CALL \them, \open, L\n\()_enarrow, L\n\()_eback
L\n\()_eback:
    neg     eax
    cmp     eax, [rF + F_QBEST]
    jle     L\n\()_eworse
    mov     ecx, [rP + P_WORD]
    mov     [rF + F_QBEST], eax
    mov     [rF + F_BESTMV], ecx
    cmp     eax, [rF + F_QALPHA]
    jg      L\n\()_ebetter
L\n\()_eworse:
    inc     dword ptr [rF + F_QI]
    jmp     L\n\()_enext
L\n\()_ebetter:
    .if \open
    mov     [rF + F_QALPHA], eax
    cmp     eax, [rF + F_BETA]
    jl      L\n\()_eworse
    .endif
    jmp     L\n\()_store
L\n\()_mated:
    PLY     eax
    sub     eax, MATE
    LEAVE

    .if \open == 0
    // a search node hopelessly below alpha asks if captures can save it. same position, the static eval
    // is known. takes a frame off on the way out like any other node, the caller puts it back
L\n\()_razor:
    dec     dword ptr [rT + T_LEFT]
    jnz     1f
    call    tick
1:  NOTE    0, 0, 1
    HASH_SCORE rax, eax, ax
    IF_MATE rax, ecx, L\n\()_rcut_mate
L\n\()_rcut:
    IF_ANSWER L\n\()_out
    cmp     byte ptr [rF + F_CNT + 3 + \us], 0
    mov     eax, [rF + F_STATIC]
    jne     L\n\()_stand
    call    stuck_\us
    test    eax, eax
    mov     eax, [rF + F_STATIC]
    jz      L\n\()_stand
    xor     eax, eax
    LEAVE
L\n\()_rcut_mate:
    mov     ecx, eax
    call    from_tt
    mov     eax, ecx
    jmp     L\n\()_rcut
    .endif
    EVALUATE_ODDS \us, \n
    HASH_BEATS_ODDS eax, \n
    CHILD_ODDS \n, \us, \them
    CHILD_ODDS \n\()e, \us, \them
.endm

// the child sees our window from the other side
// the first child's hash line has only just been sent for. if this position was new to the net the child nearly
// always is too, so run that first and look at the line after
.macro EAGER them
    cmp     word ptr [rP + P_RAN], 0
    je      1f
    cmp     byte ptr [rF + FRAME + F_CHECKED], 0
    jne     1f
    call    eager_\them
1:
.endm

.macro QUIET_CALL them, open, narrow, back
    .if \open
    mov     eA, [rF + F_BETA]
    mov     eB, [rF + F_QALPHA]
    neg     eA
    neg     eB
    mov     eax, eB
    sub     eax, eA
    cmp     eax, 1
    je      \narrow
    call    qp_\them
    jmp     \back
\narrow:
    call    qz_\them
    .else
    mov     eA, [rF + F_QALPHA]
    not     eA
    call    qz_\them
    .endif
.endm

// ---------------------------------------------------------------- the main search
// this depth's reduction for the move about to be searched, in 1024ths of a ply. uses rcx
.macro REDUCTION r
    mov     ecx, [rF + F_I]
    mov     \r, 63
    cmp     ecx, \r
    cmova   ecx, \r
    add     rcx, rcx
    add     rcx, [rF + F_REDROW]
    movsx   \r, word ptr [rcx]
.endm

// ordering score in r over 15867, toward zero. uses \t
.macro OVER_15867 r64, r32, t
    movsxd  \r64, \r32
    imul    \r64, \r64, 69295496
    mov     \t, \r64
    shr     \t, 63
    sar     \r64, 40
    add     \r64, \t
.endm

// what the node found out about itself goes where its children can't touch it. eax static eval, r14d the eval
// to go by, r13d improving
.macro KEEP
    mov     [rF + F_ALPHA], eA
    mov     [rF + F_DEPTH], eD
    mov     [rF + F_EVAL], r14d
    mov     [rF + F_TTD], eDATA
    mov     [rF + F_STATIC], eax
    mov     [rF + F_IMP], r13d
    mov     ecx, eFL
    and     ecx, 1
    shr     eFL, 1
    mov     [rF + F_CUT], ecx
    mov     [rF + F_NULLOK], eFL
    mov     dword ptr [rP + 2 * P_SIZE + P_CUT], 0
.endm

// alpha this far above the eval makes late moves more interesting: clamped to 0..512, then * 509 / 512
.macro ALPHA_GAP r, t
    xor     \t, \t
    test    \r, \r
    cmovs   \r, \t
    mov     \t, 512
    cmp     \r, \t
    cmovg   \r, \t
    imul    \r, \r, 509
    shr     \r, 9
.endm

// ways a late move gets skipped in a zero window. the move is eax, its score edx, F_I its place, qn holds how many
// quiet ones were tried before it
.macro PRUNE_QUIET us, qn, pass, skip, drop, t
    mov     ecx, [rF + \qn]
    cmp     ecx, [rF + F_QLIMIT]
    jae     \drop
    cmp     edx, [rF + F_HLIMIT]
    jl      \drop
    // the depth it would really get
    REDUCTION r8d
    mov     r9d, edx
    OVER_15867 r9, r9d, r12
    mov     eD, [rF + F_DEPTH]
    shr     r8d, 10
    mov     r13d, eD
    sub     r13d, r8d
    xor     ecx, ecx
    add     r13d, r9d
    cmovs   r13d, ecx
    cmp     r13d, eD
    cmovg   r13d, eD
    cmp     r13d, 9
    ja      \pass
    // too far below alpha for a quiet move
    lea     ecx, [rdx + rdx * 2]
    mov     r8d, ecx
    shr     r8d, 22
    add     ecx, r8d
    sar     ecx, 10
    add     ecx, [rF + F_FBASE]
    imul    r8d, r13d, 169
    add     ecx, r8d
    cmp     r13d, 8
    jg      \t\()f
    cmp     ecx, [rF + F_ALPHA]
    jle     \drop
\t:  // it just hangs the piece
    lea     ecx, [rdx + rdx]
    mov     r8d, ecx
    shr     r8d, 22
    add     ecx, r8d
    sar     ecx, 10
    imul    edx, r13d, -90
    sub     edx, ecx
    call    see_\us
    test    eax, eax
    jz      \skip
.endm
.macro PRUNE_LOUD us, pass, skip    // a capture that loses a lot this close to the leaves
    mov     ecx, [rF + F_DEPTH]
    cmp     ecx, 6
    jg      \pass
    test    edx, edx
    jns     \pass
    imul    edx, ecx, -96
    call    see_\us
    test    eax, eax
    jz      \skip
.endm
.macro DROP_QUIETS blank, ties, skip, done
    mov     ecx, [rF + F_CAPS]
    mov     eax, [rF + F_I]
    mov     r8d, [rF + F_SCAN]
    and     eax, -8
    vmovaps ymm2, [rip + blank_keys]
    cmp     ecx, 1
    jb      \done
    ja      \ties
\blank:
    vmovaps ymm0, [rF + rax * 4 + F_WORDS]
    vmovaps ymm1, [rF + rax * 4 + F_KEYS]
    vblendvps ymm1, ymm1, ymm2, ymm0    // the quiet bit is the sign
    vmovaps [rF + rax * 4 + F_KEYS], ymm1
    add     eax, 8
    cmp     eax, r8d
    jb      \blank
    jmp     \skip
\ties:
    // which of two equal captures comes first depends on how the quiet ones get swapped around, so if there
    // are any two the quiet moves have to go one by one
    cmp     dword ptr [rF + F_QLIMIT], 0
    je      \skip
    call    find_ties
    jz      \blank
    mov     dword ptr [rF + F_QLIMIT], 0
    jmp     \skip
.endm

.macro NODE n, us, them, open, ex, quiet, twin
    .p2align 6
    .globl  \n
\n:
    add     rF, FRAME
    add     rP, P_SIZE
    .if \open
    mov     [rF + F_BETA], eB
    PLY     eax
    mov     byte ptr [rT + rax + T_PVLEN], 0
    .endif
    movzx   eax, byte ptr [rF + F_CHECKED]
    add     eD, eax                 // one more in check
    .if \ex == 0
    test    eD, eD
    jle     L\quiet\()_in
    .endif
    COUNT_NODE \n
L\n\()_ticked:
    NOTE    \open, \ex, 0
    .if \open
    PLY     eax
    test    eax, eax
    jz      L\n\()_root
    .endif
    mov     r8d, [rF + F_HALF]
    .if \ex == 0
    cmp     r8d, 4
    jae     L\n\()_repeats
L\n\()_fresh:
    .endif
    // one move from here may repeat a position, then we have at least a draw
    test    eA, eA
    jns     L\n\()_window
    cmp     r8d, 3
    jae     L\n\()_upcoming
L\n\()_window:
    .if \ex == 0
    cmp     r8d, 100
    jae     L\n\()_fifty
    test    wP, 1 << 14
    jnz     L\n\()_deepest
    movzx   eax, byte ptr [rF + F_CNT]
    cmp     eax, [rT + T_MEN]
    jbe     L\n\()_tables
    .endif
L\n\()_lookup:
    PROBE
    .if \ex == 0
    mov     rax, eDATA
    shr     rax, 32
    movzx   eax, al
    cmp     eax, eD
    jge     L\n\()_deep_enough
L\n\()_go_on:
    .endif
    // no hash move: the ordering is a guess, a bit shallower will do
    xor     eax, eax
    xor     ecx, ecx
    test    r10d, 0xffff
    setz    al
    cmp     eD, 4
    setge   cl
    and     eax, ecx
    sub     eD, eax
    cmp     byte ptr [rF + F_CHECKED], 0
    jne     L\n\()_checked

    .if \open == 0 && \ex == 0
    // the line of the position after passing, in case that gets tried: the net run hides the wait
    cmp     eD, 3
    jl      1f
    test    eFL, 2
    jz      1f
    mov     rax, [rF + F_KEY]
    xor     rax, [rT + T_K + K_ZSIDE]
    FETCH_LINE rax, r8
1:
    .endif
    EVALUATE \us, \n
    // better than two plies ago? four if we were in check then
    mov     [rP + P_EVAL], eax
    mov     ecx, [rP + P_EVAL - 2 * P_SIZE]
    xor     r13d, r13d
    cmp     ecx, -INF
    cmove   ecx, [rP + P_EVAL - 4 * P_SIZE]
    cmp     eax, ecx
    setg    r13b
    .if \ex
    mov     r14d, eax
    .else
    HASH_BEATS r14d, \n, 1
    .endif

    .if \open == 0 && \ex == 0
    // this far above beta near the leaves the opponent won't catch up
    cmp     eD, 8
    jg      L\n\()_not_above
    mov     ecx, eD
    sub     ecx, r13d
    imul    ecx, ecx, -136
    add     ecx, r14d
    cmp     ecx, eA
    jg      L\n\()_far_above
L\n\()_not_above:
    .endif
    KEEP
    .if \open == 0 && \ex == 0
    // hopelessly below alpha near the leaves: can captures save it
    cmp     eD, 3
    jg      L\n\()_hope
    imul    ecx, eD, 269
    add     ecx, r14d
    cmp     ecx, eA
    jl      L\n\()_hopeless
L\n\()_hope:
    // still above beta after giving them a free move? not with only pawns, passing can be best there
    cmp     dword ptr [rF + F_NULLOK], 0
    je      L\n\()_moves
    mov     eD, [rF + F_DEPTH]
    cmp     eD, 3
    jl      L\n\()_moves
    mov     eA, [rF + F_ALPHA]
    mov     r14d, [rF + F_EVAL]
    lea     ecx, [rdi + rsi * 2 + 21]
    cmp     r14d, ecx
    jl      L\n\()_moves
    cmp     byte ptr [rF + F_CNT + 3 + \us], 0
    je      L\n\()_moves
    cmp     byte ptr [rF + F_MADE], 0
    jne     1f
    call    make_board_\them
1:  mov     [rP + P_FRAME], rF
    NULL_CHILD
    // 256 * depth / 50 + 45 over 16, and up to 3 more for how far above beta
    mov     eD, [rF + F_DEPTH]
    mov     eA, [rF + F_ALPHA]
    mov     eax, eD
    shl     eax, 8
    imul    rax, rax, 85899346      // over 50
    shr     rax, 32
    add     eax, 45
    shr     eax, 4
    mov     ecx, [rF + F_EVAL]
    mov     r8d, 3
    sub     ecx, eA
    dec     ecx
    shr     ecx, 9
    cmp     ecx, r8d
    cmova   ecx, r8d
    add     eax, ecx
    dec     eD
    sub     eD, eax
    mov     eFL, [rF + F_CUT]
    not     eA
    xor     eFL, 1
    call    zw_\them
    neg     eax
    mov     ecx, [rF + F_ALPHA]
    cmp     eax, ecx
    jle     L\n\()_moves
    // a mate found this way isn't proven
    inc     ecx
    cmp     eax, MATE_BOUND
    cmovge  eax, ecx
    LEAVE
    .endif

L\n\()_moves:
    cmp     byte ptr [rF + F_MADE], 0
    jne     1f
    call    make_board_\them
1:  HASH_MOVE_LINE
    .if \open == 0 && \ex == 0
    // with a hash move that's all there is at first, more than half of the time nobody asks for the list
    movzx   eax, word ptr [rF + F_TTD]
    test    eax, eax
    jz      L\n\()_early
    cmp     dword ptr [rF + F_DEPTH], LATE_DEPTH
    jg      L\n\()_early
    call    ana_\us
    LIST_DUE
    HASH_WORD \them
    mov     [rF + F_LATE], eax
    jmp     L\n\()_have
L\n\()_early:
    mov     dword ptr [rF + F_LATE], 0
    .endif
    call    gen_\us
    .if \open
    PLY     ecx
    test    ecx, ecx
    jnz     1f
    call    root_list
1:
    .endif
    test    eax, eax
    jz      L\n\()_no_moves
L\n\()_have:
    mov     eD, [rF + F_DEPTH]
    mov     eax, 63
    cmp     eD, eax
    cmovl   eax, eD
    shl     eax, 7
    lea     rax, [rT + rax + T_K + K_RED]
    mov     [rF + F_REDROW], rax
    mov     r13d, [rF + F_IMP]
    .if \open == 0
    // late move limit and the worst history this depth puts up with
    mov     eax, 0x7fffffff
    mov     ecx, 0x80000000
    cmp     eD, 6
    jg      1f
    lea     rcx, [rT + r13 * 8 + T_K + K_LMP]
    movzx   eax, byte ptr [rcx + rsi]
    imul    ecx, eD, -1849
1:  mov     [rF + F_QLIMIT], eax
    mov     [rF + F_HLIMIT], ecx
    mov     eax, [rF + F_EVAL]
    lea     ecx, [r13 + r13]
    add     eax, 136
    sub     eax, ecx
    mov     [rF + F_FBASE], eax
    .endif
    // the part of the reductions that's the same for every move here
    imul    r8d, r13d, 69
    sub     r8d, 69
    imul    ecx, [rF + F_CUT], 1075
    add     r8d, ecx
    .if \open
    PLY     eax
    xor     ecx, ecx
    mov     r9d, 27
    test    eax, eax
    cmovz   ecx, r9d
    lea     r8d, [r8 + rcx - 994]
    mov     eA, [rF + F_ALPHA]
    mov     [rF + F_OLDALPHA], eA
    mov     dword ptr [rF + F_RAISES], 0
    mov     dword ptr [rF + F_BESTMV], 0
    .else
    mov     eax, [rF + F_ALPHA]
    sub     eax, [rF + F_EVAL]
    ALPHA_GAP eax, ecx
    sub     r8d, eax
    .endif
    mov     [rF + F_RBASE], r8d
    mov     dword ptr [rF + F_QN], 0
    mov     dword ptr [rF + F_CN], 0
    .if \open == 0 && \ex == 0
    mov     eax, [rF + F_LATE]
    mov     dword ptr [rF + F_NEXTS], 1000000
    mov     [rF + F_NEXTW], eax
    .else
    mov     dword ptr [rF + F_NEXTW], 0
    .endif
    mov     dword ptr [rF + F_BEST], -INF
    mov     dword ptr [rF + F_I], 0
#ifdef DEFER
    mov     qword ptr [rF + F_NDEF], 0  // and F_PHASE
#endif

L\n\()_next:
#ifdef DEFER
    .if \ex == 0
    cmp     dword ptr [rF + F_PHASE], 0
    jne     L\n\()_all_done
    .endif
#endif
    .if \open == 0 && \ex == 0
    PICK    \n, F_I, L\n\()_all_done, 2
    .else
    PICK    \n, F_I, L\n\()_all_done, 1
    .endif
    test    eax, eax
    jns     L\n\()_loud
L\n\()_loud_back:
    mov     [rF + F_CURSCORE], edx
    cmp     dword ptr [rF + F_I], 0
    je      L\n\()_first
    .if \ex
    movzx   ecx, ax
    cmp     ecx, [rF + F_EXCL]
    je      L\n\()_skip
    .endif
    .if \open == 0
    // no pruning in check or before some move has escaped mate
    cmp     dword ptr [rF + F_BEST], -MATE_BOUND
    jle     L\n\()_play
    cmp     byte ptr [rF + F_CHECKED], 0
    jne     L\n\()_play
    test    eax, eax
    jns     L\n\()_loud_prune
    PRUNE_QUIET \us, F_QN, L\n\()_play, L\n\()_skip, L\n\()_drop, 11
    mov     eax, [rP + P_WORD]
    .endif

L\n\()_play:
    mov     ecx, [rF + F_DEPTH]
    dec     ecx
    .if \open
    // recaptures on the pv keep material even, look a bit further
    PLY     r8d
    test    r8d, r8d
    jz      1f
    mov     r8d, eax
    shr     r8d, MV_CAP
    and     r8d, 15
    cmp     r8d, 12 - 6 * \them
    je      1f
    mov     r8d, [rP + P_WORD - P_SIZE]
    xor     r8d, eax
    xor     r9d, r9d
    test    r8d, 63
    setz    r9b
    add     ecx, r9d
1:  ROOT_COUNT_FROM
    .endif
    mov     [rF + F_NEWD], ecx
    CHILD   \n\()l, \us, \them, 1
    .if \open == 0 && \ex == 0
    PICK_AHEAD \n, F_I, \them, 2
    .else
    PICK_AHEAD \n, F_I, \them, 1
    .endif

    // late quiet moves rarely turn out best, search them less deep
    xor     r8d, r8d
    mov     eax, [rP + P_WORD]
    mov     eD, [rF + F_DEPTH]
    test    eax, eax
    jns     L\n\()_reduced
    movzx   ecx, byte ptr [rF + F_CHECKED]
    or      cl, [rF + FRAME + F_CHECKED]
    jnz     L\n\()_reduced
    cmp     eD, 3
    jl      L\n\()_reduced
    mov     edx, [rF + F_CURSCORE]
    REDUCTION r8d
    add     r8d, [rF + F_RBASE]
    mov     r9d, edx
    OVER_15867 r9, r9d, r12
    shl     r9d, 10
    sub     r8d, r9d
    imul    ecx, edx, 239           // over 16384 toward zero
    mov     r9d, ecx
    sar     r9d, 31
    shr     r9d, 18
    add     ecx, r9d
    sar     ecx, 14
    add     r8d, ecx
    .if \open == 0
    xor     ecx, ecx
    mov     r9d, 566
    test    edx, edx
    cmovs   ecx, r9d
    add     r8d, ecx
    .endif
    xor     ecx, ecx
    mov     r9d, 780
    xor     eax, [rP + P_KILL]
    test    eax, 0xffff
    cmovz   ecx, r9d
    sub     r8d, ecx
    xor     ecx, ecx
    mov     r9d, 174
    cmp     dword ptr [rP + P_SIZE + P_CUT], 2
    cmovg   ecx, r9d
    add     r8d, ecx
    .if \open
    xor     ecx, ecx
    mov     r9d, 1146
    cmp     dword ptr [rF + F_RAISES], 0
    cmovne  ecx, r9d
    add     r8d, ecx
    mov     eax, [rF + F_ALPHA]
    sub     eax, [rF + F_EVAL]
    ALPHA_GAP eax, ecx
    sub     r8d, eax
    .endif
    xor     ecx, ecx
    test    r8d, r8d
    cmovs   r8d, ecx
    shr     r8d, 10
    lea     ecx, [rsi - 2]
    cmp     r8d, ecx
    cmovg   r8d, ecx
L\n\()_reduced:
    mov     eD, [rF + F_NEWD]
    mov     eA, [rF + F_ALPHA]
    mov     [rF + F_REDUCED], r8d
    sub     eD, r8d
    not     eA
    mov     eFL, 3
#ifdef DEFER
    .if \ex == 0
    // another thread at the same position? then something else first
    cmp     dword ptr [rT + T_SMP], 0
    je      L\n\()_go
    cmp     eD, DEFER
    jl      L\n\()_go
    mov     r8, [rF + FRAME + F_KEY]
    lea     r9, [rip + C(shared) + E_BUSY]
    mov     rcx, r8
    mov     rax, r8
    shr     rcx, 32
    and     ecx, 4095
    xchg    [r9 + rcx * 8], rax     // in one go, or two threads could both think it's theirs
    cmp     rax, r8
    je      L\n\()_busy
L\n\()_mark:
    inc     ecx
    mov     [rP + P_MARK], ecx
L\n\()_go:
    .endif
#endif
    call    zw_\them
    neg     eax
    mov     ecx, 1
    cmp     eax, [rF + F_ALPHA]
    jg      L\n\()_surprise
L\n\()_scored:
    mov     [rF + F_BEATS], ecx
#ifdef DEFER
    .if \ex == 0
    mov     ecx, [rP + P_MARK]
    test    ecx, ecx
    jnz     L\n\()_unmark
L\n\()_unmarked:
    .endif
#endif
L\n\()_scored_first:
    .if \open
    ROOT_COUNT_TO
    .endif
    mov     ecx, [rF + F_BEST]
    cmp     eax, ecx
    cmovg   ecx, eax
    mov     [rF + F_BEST], ecx
    cmp     eax, [rF + F_ALPHA]
    jg      L\n\()_better
L\n\()_tried:
    mov     eax, [rP + P_WORD]
    test    eax, eax
    jns     L\n\()_loud_tried
    mov     ecx, [rF + F_QN]
    mov     [rF + rcx * 4 + F_WORDS], eax
    inc     ecx
    mov     [rF + F_QN], ecx
L\n\()_skip:
    inc     dword ptr [rF + F_I]
    jmp     L\n\()_next

L\n\()_loud_tried:
    mov     ecx, eax
    shr     ecx, MV_CAP
    and     ecx, 15
    cmp     ecx, 12 - 6 * \them
    je      L\n\()_skip
    mov     ecx, [rF + F_CN]
    mov     [rF + rcx * 4 + F_CTRIED], eax
    inc     ecx
    mov     [rF + F_CN], ecx
    jmp     L\n\()_skip

#ifdef DEFER
    .if \ex == 0
L\n\()_unmark:
    lea     r9, [rip + C(shared) + E_BUSY]
    mov     dword ptr [rP + P_MARK], 0
    mov     qword ptr [r9 + rcx * 8 - 8], 0
    jmp     L\n\()_unmarked
L\n\()_busy:
    mov     r10d, [rF + F_NDEF]
    cmp     dword ptr [rF + F_PHASE], 0
    jne     L\n\()_mark            // there's nothing else left to do
    cmp     r10d, MAX_DEFER
    jae     L\n\()_mark
    mov     eax, [rP + P_WORD]
    mov     r8d, [rF + F_REDUCED]
    mov     r9d, [rF + F_NEWD]
    mov     [rF + r10 * 8 + F_DEFER], eax
    mov     [rF + r10 * 8 + F_DEFER + 4], r8w
    mov     [rF + r10 * 8 + F_DEFER + 6], r9w
    inc     r10d
    mov     [rF + F_NDEF], r10d
    .if \open == 0
    test    eax, eax
    jns     L\n\()_skip
    mov     ecx, [rF + F_QLIMIT]    // it counts as tried for the late move limit
    sub     ecx, 1
    adc     ecx, 0
    mov     [rF + F_QLIMIT], ecx
    .endif
    jmp     L\n\()_skip
L\n\()_again:
    mov     eax, [rF + r8 * 8 + F_DEFER]
    movzx   ecx, word ptr [rF + r8 * 8 + F_DEFER + 4]
    movzx   edx, word ptr [rF + r8 * 8 + F_DEFER + 6]
    inc     r8d
    mov     [rF + F_PHASE], r8d
    mov     [rP + P_WORD], eax
    mov     [rF + F_REDUCED], ecx
    mov     [rF + F_NEWD], edx
    .if \open
    ROOT_COUNT_FROM
    .endif
    mov     eax, [rP + P_WORD]
    CHILD   \n\()x, \us, \them, 1
    mov     r8d, [rF + F_REDUCED]
    jmp     L\n\()_reduced
    .endif
#endif

    .if \open == 0 && \ex == 0
L\n\()_late:          // the hash move didn't end it, so now it takes the list after all
    call    late
    jmp     L\n\()_whole
    .endif
L\n\()_loud:
    dec     dword ptr [rF + F_CAPS]
    jmp     L\n\()_loud_back

    .if \open == 0
L\n\()_loud_prune:    // a capture that loses a lot this close to the leaves
    PRUNE_LOUD \us, L\n\()_play, L\n\()_skip
    mov     eax, [rP + P_WORD]
    jmp     L\n\()_play
L\n\()_drop:          // every quiet move after this one would go too: blank them all
    DROP_QUIETS L\n\()_blank, L\n\()_ties, L\n\()_skip, L\n\()_all_done
    .endif

    // it beat alpha at a reduced depth: a big surprise gets a deeper look, a marginal one a shallower one
L\n\()_surprise:
    cmp     dword ptr [rF + F_REDUCED], 0
    je      L\n\()_confirm
    mov     eD, [rF + F_NEWD]
    mov     r8d, [rF + F_BEST]
    lea     r9d, [r8 + rsi * 2 + 31]
    add     r8d, 4
    xor     ecx, ecx
    cmp     eax, r9d
    setg    cl                      // deeper
    xor     r9d, r9d
    cmp     eax, r8d
    setl    r9b                     // shallower, unless both hold
    mov     r12d, ecx
    xor     r12d, 1
    and     r9d, r12d
    add     eD, ecx
    sub     eD, r9d
    mov     eA, [rF + F_ALPHA]
    mov     eFL, [rF + F_CUT]
    not     eA
    xor     eFL, 1
    or      eFL, 2
    mov     dword ptr [rF + F_BEATS], 2
    call    zw_\them
    neg     eax
    mov     ecx, [rF + F_BEATS]
L\n\()_confirm:
    .if \open
    cmp     eax, [rF + F_ALPHA]
    jle     L\n\()_scored
    cmp     eax, [rF + F_BETA]
    jge     L\n\()_scored
    inc     ecx
    mov     [rF + F_BEATS], ecx
    mov     eA, [rF + F_BETA]
    mov     eB, [rF + F_ALPHA]
    mov     eD, [rF + F_NEWD]
    neg     eA
    neg     eB
    mov     eFL, 2
    call    pv_\them
    neg     eax
    mov     ecx, [rF + F_BEATS]
    jmp     L\n\()_scored
    .else
    jmp     L\n\()_scored
    .endif

L\n\()_first:
    cmp     edx, 1000000
    jne     L\n\()_first_other
    // the hash move
    test    eax, eax
    js      1f
    add     dword ptr [rF + F_RBASE], 146
1:
    .if \ex
    jmp     L\n\()_first_other
    .else
    mov     r9d, [rF + F_DEPTH]
    lea     r8d, [r9 - 1]           // how deep it'll be looked at
    .if \open
    PLY     ecx
    test    ecx, ecx
    jz      L\n\()_first_go
    .endif
    mov     eDATA, [rF + F_TTD]
    cmp     r9d, 5
    jl      L\n\()_first_shallow
    // is it the only good move? everything else against a bit less than what the hash says it's worth
    mov     rcx, eDATA
    shr     rcx, 32
    movzx   r12d, cl
    add     r12d, 3
    cmp     r12d, r9d
    jl      L\n\()_first_extend
    shr     ecx, 8
    and     ecx, 3
    cmp     ecx, 1
    je      L\n\()_first_extend
    HASH_SCORE rcx, ecx, cx
    IF_MATE rcx, r12d, L\n\()_first_extend
    mov     [rF + F_CUR], eax
    lea     edx, [r9 + r9]
    sub     ecx, edx
    mov     [rF + F_REDUCED], ecx   // free until the next move
    vmovdqa ymm0, [rF]
    vmovdqa ymm1, [rF + 32]
    vmovdqa ymm2, [rF + F_BB]
    vmovdqa ymm3, [rF + F_BB + 32]
    vmovdqa ymm4, [rF + F_SQ]
    vmovdqa ymm5, [rF + F_SQ + 32]
    vmovdqa [rF + FRAME], ymm0
    vmovdqa [rF + FRAME + 32], ymm1
    vmovdqa [rF + FRAME + F_BB], ymm2
    vmovdqa [rF + FRAME + F_BB + 32], ymm3
    vmovdqa [rF + FRAME + F_SQ], ymm4
    vmovdqa [rF + FRAME + F_SQ + 32], ymm5
    movzx   eax, ax
    mov     [rF + FRAME + F_EXCL], eax
    lea     eA, [rcx - 1]
    lea     eD, [r9 - 1]
    shr     eD, 1
    mov     eFL, [rF + F_CUT]
    sub     rP, P_SIZE
    call    zx_\us
    add     rP, P_SIZE
    // that ran at this ply too
    mov     [rP + P_FRAME], rF
    mov     ecx, eax
    mov     eax, [rF + F_CUR]
    mov     r12d, [rF + F_REDUCED]
    mov     [rP + P_WORD], eax
    mov     r9d, [rF + F_DEPTH]
    cmp     ecx, r12d
    jge     L\n\()_company
    mov     r8d, r9d                // one deeper
    .if \open == 0
    // way below, so it's really the only move. not too often on one line
    sub     r12d, 20
    cmp     ecx, r12d
    jge     L\n\()_first_extend
    cmp     dword ptr [rF + F_DEXT], 7
    jge     L\n\()_first_extend
    inc     r9d
    mov     [rF + F_NEWD], r9d
    CHILD   \n\()d, \us, \them, 1
    inc     dword ptr [rF + FRAME + F_DEXT]
    jmp     L\n\()_first_call
    .else
    jmp     L\n\()_first_extend
    .endif
L\n\()_company:
    .if \open
    cmp     r12d, [rF + F_BETA]
    jge     L\n\()_multi_cut
    .else
    cmp     r12d, [rF + F_ALPHA]
    jg      L\n\()_multi_cut
    .endif
    // something else beats beta too, or the node should fail high either way: look less deep
    mov     eDATA, [rF + F_TTD]
    HASH_SCORE rcx, ecx, cx
    xor     r12d, r12d
    .if \open
    cmp     ecx, [rF + F_BETA]
    setge   r12b
    .else
    cmp     ecx, [rF + F_ALPHA]
    setg    r12b
    .endif
    or      r12d, [rF + F_CUT]
    lea     r8d, [r9 - 1]
    sub     r8d, r12d
    jmp     L\n\()_first_extend
L\n\()_multi_cut:
    mov     eax, r12d
    LEAVE
L\n\()_first_shallow:
    .if \open == 0
    // the eval says fail low but a search said this move does better, look a ply further
    cmp     r9d, 4
    jge     L\n\()_first_go
    cmp     byte ptr [rF + F_CHECKED], 0
    jne     L\n\()_first_go
    mov     rcx, eDATA
    shr     rcx, 40
    and     ecx, 3
    cmp     ecx, 2
    jne     L\n\()_first_go
    mov     ecx, [rF + F_STATIC]
    add     ecx, 49
    cmp     ecx, [rF + F_ALPHA]
    jg      L\n\()_first_go
    inc     r8d
    jmp     L\n\()_first_go
    .endif
L\n\()_first_extend:
    .endif
    .if \open
    // recaptures get at least one more
    PLY     ecx
    test    ecx, ecx
    jz      L\n\()_first_go
    mov     ecx, eax
    shr     ecx, MV_CAP
    and     ecx, 15
    cmp     ecx, 12 - 6 * \them
    je      L\n\()_first_go
    mov     ecx, [rP + P_WORD - P_SIZE]
    xor     ecx, eax
    test    ecx, 63
    jnz     L\n\()_first_go
    mov     ecx, [rF + F_DEPTH]
    cmp     r8d, ecx
    cmovl   r8d, ecx
    .endif
    jmp     L\n\()_first_go

L\n\()_first_other:
    mov     r8d, [rF + F_DEPTH]
    dec     r8d
    .if \ex
    movzx   ecx, ax
    cmp     ecx, [rF + F_EXCL]
    je      L\n\()_skip
    .endif
    .if \open
    jmp     L\n\()_first_extend
    .endif
L\n\()_first_go:
    mov     [rF + F_NEWD], r8d
    .if \open
    ROOT_COUNT_FROM
    .endif
    CHILD   \n\()f, \us, \them, 1
    .if \open == 0 && \ex == 0
    PICK_AHEAD \n\()f, F_I, \them, 2
    .else
    PICK_AHEAD \n\()f, F_I, \them, 1
    .endif
L\n\()_first_call:
    cmp     dword ptr [rF + F_CURSCORE], 1000000
    je      1f                      // what's behind the hash move we have nearly always seen
    EAGER   \them
1:
    mov     eD, [rF + F_NEWD]
    mov     dword ptr [rF + F_BEATS], 1
    .if \open
    mov     eA, [rF + F_BETA]
    mov     eB, [rF + F_ALPHA]
    neg     eA
    neg     eB
    mov     eFL, 2
    call    pv_\them
    .else
    mov     eA, [rF + F_ALPHA]
    mov     eFL, [rF + F_CUT]
    not     eA
    xor     eFL, 1
    or      eFL, 2
    call    zw_\them
    .endif
    neg     eax
    jmp     L\n\()_scored_first

L\n\()_better:
    .if \open
    mov     [rF + F_ALPHA], eax
    mov     ecx, [rP + P_WORD]
    inc     dword ptr [rF + F_RAISES]
    mov     [rF + F_BESTMV], ecx
    call    extend_pv
    mov     eax, [rF + F_ALPHA]
    cmp     eax, [rF + F_BETA]
    jl      L\n\()_tried
    .endif
    // a cutoff
    call    reward_\us
    .if \ex == 0
    mov     eax, [rF + F_BEST]
    mov     ecx, [rP + P_WORD]
    mov     edx, [rF + F_DEPTH]
    mov     r8d, 2
    call    tt_put
    // only learn from what says something about the eval: not in check, not a capture that won, and the
    // bound has to point the right way
    cmp     byte ptr [rF + F_CHECKED], 0
    jne     1f
    cmp     dword ptr [rP + P_WORD], 0
    jns     1f
    mov     eax, [rF + F_BEST]
    cmp     eax, [rF + F_STATIC]
    jle     1f
    call    learn_\us
1:
    .endif
    mov     eax, [rF + F_BEST]
    .if \open == 0 && \ex == 0
    // a score far above beta is mostly luck of the window, pull it in, less so the deeper it was
    mov     r8d, [rF + F_ALPHA]
    inc     r8d
    IF_MATE rax, ecx, 2f
    IF_MATE r8, ecx, 2f
    imul    ecx, [rF + F_DEPTH], 94
    imul    eax, ecx
    imul    r8d, r8d, 100
    add     ecx, 100
    add     eax, r8d
    cdq
    idiv    ecx
2:
    .endif
    LEAVE

L\n\()_all_done:
    .if \ex
    mov     eax, [rF + F_BEST]
    LEAVE
    .else
#ifdef DEFER
    mov     r8d, [rF + F_PHASE]
    cmp     r8d, [rF + F_NDEF]
    jb      L\n\()_again
#endif
    .if \open
    mov     ecx, [rF + F_BESTMV]
    mov     r8d, 3
    test    ecx, ecx
    jnz     2f
    .endif
    // nothing worked for us here, so the quiet move that got them here was a good one
    mov     eax, [rP + P_WORD - P_SIZE]
    cmp     dword ptr [rF + F_HALF], 0
    je      1f
    mov     ecx, eax
    and     ecx, 0x300 << MV_PIDX   // both set is no move at all
    cmp     ecx, 0x300 << MV_PIDX
    je      1f
    and     eax, 0xfff
    HISTORY_BONUS r8d, ecx
    call    good_move_\them
1:  xor     ecx, ecx
    mov     r8d, 1
2:  mov     [rF + F_REDUCED], r8d
    mov     eax, [rF + F_BEST]
    mov     edx, [rF + F_DEPTH]
    call    tt_put
    cmp     byte ptr [rF + F_CHECKED], 0
    jne     3f
    mov     eax, [rF + F_BEST]
    .if \open
    cmp     dword ptr [rF + F_REDUCED], 1
    je      4f
    cmp     dword ptr [rF + F_BESTMV], 0
    jns     3f                      // exact: whatever the eval was, but not a capture
    jmp     5f
4:
    .endif
    cmp     eax, [rF + F_STATIC]
    jge     3f
5:  call    learn_\us
3:  mov     eax, [rF + F_BEST]
    LEAVE
    .endif

L\n\()_no_moves:
    xor     eax, eax
    cmp     byte ptr [rF + F_CHECKED], 0
    je      1f
    PLY     eax
    sub     eax, MATE
1:  LEAVE

L\n\()_checked:       // the eval means nothing in check, every move gets looked at anyway
    mov     eax, -INF
    mov     [rP + P_EVAL], eax
    mov     [rF + F_RAW], eax
    mov     r14d, eax
    xor     r13d, r13d
    KEEP
    jmp     L\n\()_moves

L\n\()_tick:
    call    tick
    jmp     L\n\()_ticked

    .if \open
L\n\()_root:
    mov     dword ptr [rP + P_CUT], 0
    mov     dword ptr [rP + P_SIZE + P_CUT], 0
    jmp     L\n\()_lookup
    .endif

    .if \ex == 0
L\n\()_repeats:       // reversible moves behind us, have we been here before
    mov     rax, [rF + F_KEY]
    mov     rcx, [rP + P_KEYP]
    mov     r9d, 4
    xor     r12d, r12d
1:  cmp     rax, [rcx - 32]
    je      3f
2:  add     r9d, 2
    sub     rcx, 16
    cmp     r9d, r8d
    jbe     1b
    jmp     L\n\()_fresh
3:  PLY     r13d                    // once inside this search is a draw, before it takes two
    cmp     r9d, r13d
    jb      L\n\()_draw
    test    r12d, r12d
    jnz     L\n\()_draw
    inc     r12d
    jmp     2b
    .endif
L\n\()_draw:
    .if \ex
    mov     dword ptr [rP + 2 * P_SIZE + P_CUT], 0  // the search around this one goes on with that
    .endif
    xor     eax, eax
    LEAVE
L\n\()_upcoming:
    call    upcoming_\us
    mov     r8d, [rF + F_HALF]
    test    eax, eax
    jz      L\n\()_window
    .if \open
    xor     eA, eA
    cmp     dword ptr [rF + F_BETA], 1
    jl      L\n\()_draw
    je      L\twin\()_window        // the window isn't open any more
    jmp     L\n\()_window
    .else
    jmp     L\n\()_draw
    .endif

    .if \ex == 0
L\n\()_fifty:         // the fifty move rule doesn't apply if this move was checkmate
    cmp     byte ptr [rF + F_CHECKED], 0
    je      L\n\()_draw
    call    stuck_\us
    test    eax, eax
    jz      L\n\()_draw
    PLY     eax
    sub     eax, MATE
    LEAVE
L\n\()_deepest:
    call    net_\us
    LEAVE
L\n\()_tables:        // the tablebases know it if nobody may castle and a pawn or a capture just moved
    movzx   eax, byte ptr [rF + F_CAST]
    or      eax, r8d
    jnz     L\n\()_lookup
    push    rdi
    push    rsi
    push    rdx
    cmp     byte ptr [rF + F_MADE], 0
    jne     1f
    call    make_board_\them
1:  mov     esi, 1 - \us
    call    ask_tables
    pop     rdx
    pop     rsi
    pop     rdi
    cmp     eax, -2
    je      L\n\()_lookup
    // well above any eval but below mate, and sooner is better
    PLY     ecx
    sub     ecx, MATE_BOUND - MAX_PLY
    neg     ecx
    imul    eax, ecx
    LEAVE

    .if \open
    // the pv goes on so there's always a full line, unless one side has already proven a mate
L\n\()_deep_enough:
    PLY     eax
    test    eax, eax
    jz      L\n\()_go_on
    HASH_SCORE rcx, ecx, cx
    call    from_tt
    mov     r8, eDATA
    shr     r8, 40
    and     r8d, 3
    cmp     ecx, MATE_BOUND
    jl      1f
    cmp     r8d, 1
    je      L\n\()_go_on
    cmp     r8d, 3
    je      2f
    cmp     ecx, eA
    jg      2f
    jmp     L\n\()_go_on
1:  cmp     ecx, -MATE_BOUND
    jg      L\n\()_go_on
    cmp     r8d, 2
    je      L\n\()_go_on
    cmp     r8d, 3
    je      2f
    cmp     ecx, [rF + F_BETA]
    jge     L\n\()_go_on
2:  mov     eax, ecx
    LEAVE
    .else
L\n\()_deep_enough:
    HASH_SCORE rax, eax, ax
    IF_MATE rax, ecx, L\n\()_cut_mate
L\n\()_cut:
    IF_ANSWER L\n\()_answered
    jmp     L\n\()_go_on
L\n\()_answered:
    LEAVE
L\n\()_cut_mate:
    mov     ecx, eax
    call    from_tt
    mov     eax, ecx
    jmp     L\n\()_cut

L\n\()_far_above:
    lea     ecx, [rdi + 1]
    IF_MATE rcx, r8d, L\n\()_not_above
    mov     eax, r14d
    mov     r8d, r14d
    sub     r8d, ecx
    imul    r8d, r8d, 500
    shr     r8d, 10
    sub     eax, r8d
    LEAVE

L\n\()_hopeless:
    call    L\quiet\()_razor
    add     rF, FRAME
    add     rP, P_SIZE
    cmp     eax, [rF + F_ALPHA]
    jg      L\n\()_hope
    LEAVE
    .endif
    HASH_BEATS_ODDS r14d, \n
    .if \open == 0
    CHILD_ODDS \n\()d, \us, \them
    .endif
    .endif
    EVALUATE_ODDS \us, \n
    CHILD_ODDS \n\()l, \us, \them
#ifdef DEFER
    .if \ex == 0
    CHILD_ODDS \n\()x, \us, \them
    .endif
#endif
    CHILD_ODDS \n\()f, \us, \them
.endm

// ---------------------------------------------------------------- shared pieces
// one history number moves toward +-16384 without ever passing it. op add for a reward, sub for the opposite.
// uses r12 to r14
// rT T_LEARNED, r15 where the next note of what a number was goes
.macro BUMP at, by, op
    movsx   r12d, word ptr [\at]
    lea     r13, [\at]
    mov     [r15 + 4], r12d
    sub     r13, rT
    mov     [r15], r13d
    add     r15, 8
    mov     r13d, r12d
    imul    r13d, \by
    mov     r14d, r13d
    sar     r14d, 31
    shr     r14d, 18
    add     r13d, r14d
    sar     r13d, 14
    \op     r12d, \by
    sub     r12d, r13d
    mov     [\at], r12w
.endm

// min(60 d d + 32 d, 1603)
.macro HISTORY_BONUS r, t
    mov     \t, [rF + F_DEPTH]
    imul    \r, \t, 60
    add     \r, 32
    imul    \r, \t
    mov     \t, 1603
    cmp     \r, \t
    cmovg   \r, \t
.endm

// the child after passing: same pieces, their turn, the clock at 0 so repetitions can't reach past it
.macro NULL_CHILD
    mov     dword ptr [rP + P_WORD], NO_PIDX << MV_PIDX
    movzx   ecx, byte ptr [rF + F_EP]
    mov     rax, [rF + F_KEY]
    xor     r8d, r8d
    mov     r9d, ecx
    and     r9d, 7
    mov     r9, [rT + r9 * 8 + T_K + K_ZEP]
    cmp     ecx, NO_SQ
    cmove   r9, r8
    xor     rax, [rT + T_K + K_ZSIDE]
    xor     rax, r9
    mov     rcx, [rP + P_SIZE + P_KEYP]
    mov     [rF + FRAME + F_KEY], rax
    mov     [rcx], rax
    FETCH_LINE rax, rcx
    mov     [rF + FRAME + F_LINE], rax
    mov     rcx, [rF + F_PKEY]
    mov     r8, [rF + F_NPK]
    mov     r9, [rF + F_NPK + 8]
    mov     rax, [rF + F_CNT]
    mov     [rF + FRAME + F_PKEY], rcx
    mov     [rF + FRAME + F_NPK], r8
    mov     [rF + FRAME + F_NPK + 8], r9
    mov     [rF + FRAME + F_CNT], rax
    movzx   ecx, byte ptr [rF + F_CAST]
    or      ecx, NO_SQ << 8
    shl     rcx, 32
    mov     r8d, [rF + F_DEXT]
    mov     [rF + FRAME + F_HALF], rcx
    mov     [rF + FRAME + F_DEXT], r8
    mov     dword ptr [rP + P_SIZE + P_READY], 0
.endm

// nodes spent under each root move. these keep rax and rcx, and rax
.macro ROOT_COUNT_FROM
    mov     r8, [rT + T_TOTAL]
    mov     r9d, [rT + T_LEFT]
    sub     r8, r9
    mov     [rF + F_NODES0], r8
.endm
.macro ROOT_COUNT_TO
    PLY     ecx
    test    ecx, ecx
    jnz     1f
    mov     r8, [rT + T_TOTAL]
    mov     r9d, [rT + T_LEFT]
    sub     r8, r9
    sub     r8, [rF + F_NODES0]
    mov     ecx, [rP + P_WORD]
    and     ecx, 0xfff
    add     [rT + rcx * 8 + T_ROOTN], r8
1:
.endm

// nanoseconds on a clock that only goes forward, in rax. an ordinary c call otherwise, the stack can be
// anywhere
    .p2align 4
    .globl  clock_ns
clock_ns:
    push    r12
    mov     r12, rsp
    sub     rsp, 32
    and     rsp, -16
    vzeroupper
#ifdef __APPLE__
    mov     edi, 6                  // CLOCK_MONOTONIC
#else
    mov     edi, 1
#endif
    lea     rsi, [rsp]
    call    C(clock_gettime)
    imul    rax, [rsp], 1000000000
    add     rax, [rsp + 8]
    mov     rsp, r12
    pop     r12
    ret

// what the tablebases say about the board at rF. esi: 1 if white is to move. eax = 1 a win, 0, -1 or -2, not in them.
// uses what a c call does
    .p2align 4
ask_tables:
    push    r12
    mov     r12, rsp
    and     rsp, -16
    vzeroupper
    lea     rdi, [rF + F_BB]
    movzx   edx, byte ptr [rF + F_EP]
    call    C(tb_wdl)
    mov     rsp, r12
    pop     r12
    ret

// a root the tablebases call a draw: only the moves that hold it stay in the list at rF. eax how many there are, then
// how many are left. a key's low byte says where its move is, so it changes with the place. uses rcx, rdx, r8 to r11
    .p2align 4
root_list:
    lea     r11, [rip + C(shared)]
    mov     r10d, [r11 + E_KEEPN]
    test    r10d, r10d
    jz      7f
    xor     ecx, ecx
    xor     edx, edx
1:  mov     r8d, [rF + rcx * 4 + F_WORDS]
    mov     r9d, r10d
2:  cmp     r8w, [r11 + r9 * 2 + E_KEEP - 2]
    je      3f
    dec     r9d
    jnz     2b
    jmp     4f
3:  mov     r9d, [rF + rcx * 4 + F_KEYS]
    mov     [rF + rdx * 4 + F_WORDS], r8d
    mov     r8d, edx
    not     r8d
    mov     r9b, r8b
    mov     [rF + rdx * 4 + F_KEYS], r9d
    inc     edx
4:  inc     ecx
    cmp     ecx, eax
    jb      1b
    mov     [rF + F_LIMIT], edx
    mov     [rF + F_SCAN], edx
    mov     ecx, edx
5:  cmp     ecx, eax
    jae     6f
    mov     dword ptr [rF + rcx * 4 + F_KEYS], 0x80000000
    inc     ecx
    jmp     5b
6:  mov     eax, edx
7:  ret

    .p2align 4
// every 1024 nodes: time to stop? the main thread looks at the clock, helpers stop when it does and leave a
// depth it has finished. keeps rdx, rsi, rdi, r10
tick:
    mov     rax, [rT + T_TOTAL]
    lea     rcx, [rip + C(shared)]
    mov     dword ptr [rT + T_LEFT], TICK
    add     rax, TICK
    mov     [rT + T_TOTAL], rax
    cmp     dword ptr [rT + T_ID], 0
    jne     3f
    cmp     dword ptr [rcx + E_STOPREQ], 0
    jne     9f
    mov     rcx, [rT + T_NODELIMIT]
    test    rcx, rcx
    jz      1f
    cmp     rax, rcx
    jae     9f
1:  cmp     qword ptr [rT + T_DEADLINE], 0
    je      2f
    push    rdx
    push    rsi
    push    rdi
    push    r10
    call    clock_ns
    pop     r10
    pop     rdi
    pop     rsi
    pop     rdx
    cmp     rax, [rT + T_DEADLINE]
    jae     9f
2:
    ret
3:  cmp     dword ptr [rcx + E_STOPALL], 0
    jne     9f
    mov     eax, [rcx + E_DONE]
    cmp     eax, [rT + T_ITER]
    jae     9f
    ret
9:
#ifdef DEFER
    // nobody has to wait for what we were looking at
    lea     rax, [rip + C(shared) + E_BUSY]
    lea     rcx, [rT + T_PLY0]
4:  mov     r8d, [rP + P_MARK]
    test    r8d, r8d
    jz      5f
    mov     qword ptr [rax + r8 * 8 - 8], 0
    mov     dword ptr [rP + P_MARK], 0
5:  sub     rP, P_SIZE
    cmp     rP, rcx
    jae     4b
#endif
    mov     rsp, [rT + T_ABORTSP]
    jmp     iterate_stopped

    .p2align 4
// a stored mate score is a distance from its node. ecx as this ply sees it. uses r8
from_tt:
    PLY     r8d
    cmp     ecx, MATE_BOUND
    jl      1f
    sub     ecx, r8d
    ret
1:  cmp     ecx, -MATE_BOUND
    jg      2f
    add     ecx, r8d
2:  ret

// one entry's usefulness against the least so far. uses rcx, r12 to r14
.macro WORTH off
    mov     r12, [rdi + \off + 8]
    mov     rcx, [rdi + \off]
    mov     r13, r12
    xor     rcx, r12                // its key
    shr     r12, 32
    shr     r13, 48
    movzx   r12d, r12b              // its depth
    movzx   r13d, r13b              // the search it's from
    lea     r14d, [r12 - 16]
    cmp     r13d, r9d
    cmovne  r12d, r14d
    lea     r13, [rdi + \off]
    cmp     rcx, rsi
    cmove   r12d, [rip + own_slot]
    cmp     r12d, r10d
    cmovl   r10d, r12d
    cmovl   r11, r13
.endm

    .p2align 4
// tt_put(eax = score, ecx = move, edx = depth, r8d = bound) for the node at rF. uses everything
tt_put:
    IF_MATE rax, r9d, 8f
1:  mov     rsi, [rF + F_KEY]
    push    rcx
    mov     rdi, [rF + F_LINE]
    mov     r9d, [rT + T_AGE]
    mov     r10d, 1000
    mov     r11, rdi
    // the slot that has this key, else the least useful one: shallow, or left by an older search
    WORTH   0
    WORTH   16
    WORTH   32
    WORTH   48
    pop     rcx
    mov     r13, [r11 + 8]
    mov     r12, [r11]
    xor     r12, r13
    // a deeper result from this same search is worth more than a shallow new one, unless that's exact
    mov     r14, r13
    shr     r14, 32
    movzx   r10d, r14b
    shr     r14d, 16
    movzx   r14d, r14b
    cmp     r14d, r9d
    jne     2f
    sub     r10d, 2
    cmp     edx, r10d
    jge     2f
    cmp     r8d, 3
    je      2f
    test    r12, r12
    jnz     9f
2:  // don't lose a good move just because this search didn't find one
    movzx   ecx, cx
    movzx   r13d, r13w
    xor     r10d, r10d
    cmp     r12, rsi
    cmovne  r13d, r10d
    test    ecx, ecx
    cmovz   ecx, r13d
    mov     r10d, 127
    cmp     edx, r10d
    cmovg   edx, r10d
    shl     r9d, 16
    shl     r8d, 8
    or      r9d, r8d
    or      r9d, edx
    shl     r9, 32
    shl     eax, 16
    or      eax, ecx
    or      r9, rax
    xor     rsi, r9
    mov     [r11 + 8], r9
    mov     [r11], rsi
9:  ret
8:  PLY     r9d
    test    eax, eax
    js      3f
    add     eax, r9d
    jmp     1b
3:  sub     eax, r9d
    jmp     1b

    .p2align 4
// the line that starts with this node's move and goes on with the child's. uses rax, rcx, rdx, r8, r9
extend_pv:
    PLY     eax
    mov     ecx, eax
    shl     ecx, 8
    lea     rcx, [rT + rcx + T_PV]
    movzx   edx, byte ptr [rT + rax + T_PVLEN + 1]
    lea     r8d, [rdx + 1]
    mov     [rT + rax + T_PVLEN], r8b
    mov     r9d, [rP + P_WORD]
    mov     [rcx], r9w
    lea     r8, [rcx + 256]
    test    edx, edx
    jz      2f
1:  movzx   r9d, word ptr [r8]
    add     r8, 2
    add     rcx, 2
    mov     [rcx], r9w
    dec     edx
    jnz     1b
2:  ret

    .p2align 4
// zf = no two of the ecx captures left are worth the same. eax to r8d is where to look, ymm2 blank keys.
// keeps those. uses r9 to r14, ymm0, ymm1
find_ties:
    cmp     ecx, 92 / 4             // where the captures were isn't needed any more, that's our scratch
    ja      5f
    mov     r9d, eax
    xor     r10d, r10d              // seen so far
1:  vmovaps ymm1, [rF + r9 * 4 + F_KEYS]
    vpcmpeqd ymm0, ymm1, ymm2
    vorps   ymm0, ymm0, [rF + r9 * 4 + F_WORDS]
    vmovmskps r11d, ymm0            // quiet or gone
    xor     r11d, 255
    jz      4f
2:  tzcnt   r12d, r11d
    BLSR    r11, r11
    add     r12d, r9d
    mov     r13d, [rF + r12 * 4 + F_KEYS]
    mov     r14d, r10d
    sar     r13d, 8
    jmp     6f
3:  cmp     r13d, [rF + r14 * 4 + F_CAPPOS]
    je      5f
6:  dec     r14d
    jns     3b
    mov     [rF + r10 * 4 + F_CAPPOS], r13d
    inc     r10d
    test    r11d, r11d
    jnz     2b
4:  add     r9d, 8
    cmp     r9d, r8d
    jb      1b
    xor     r9d, r9d
    ret
5:  or      r9d, 1
    ret

.macro HELPERS us, them
    .p2align 4
// the child's eval into its place next to the hash line, before that is even here. uses everything
eager_\us:
    add     rF, FRAME
    add     rP, P_SIZE
    call    net_\us
    movsx   ecx, ax
    mov     r8, [rF + F_KEY]
    mov     r9, r8
#ifdef EVALS_APART
    and     r9d, EVAL_SLOTS - 1
#else
    rol     r9, 1
    and     r9d, 7
#endif
    mov     r8w, ax
    cmp     ecx, eax
    jne     1f
#ifdef EVALS_APART
    mov     rcx, [rT + T_EVALBASE]
    mov     [rcx + r9 * 8], r8
#else
    mov     rcx, [rF + F_LINE]
    mov     [rcx + r9 * 8 + 64], r8
#endif
1:  sub     rF, FRAME
    sub     rP, P_SIZE
    ret

    .p2align 4
// the slots of both colors' pieces in their correction tables: a hash of the bitboards, remembered by key.
// keeps rdx, rsi, rdi, r10
memo_\us:
    cmp     byte ptr [rF + F_MADE], 0
    jne     1f
    call    make_board_\them
1:  movabs  r14, 0x9e3779b97f4a7c15
    xor     r13d, r13d              // color
2:  mov     rax, [rF + r13 * 8 + F_NPK]
    mov     rcx, [rF + r13 * 8 + F_WHITE]
    xor     r8d, r8d
    mov     r9d, 1
3:  mov     r11, [rF + r9 * 8 + F_BB]
    and     r11, rcx
    xor     r8, r11
    imul    r8, r14
    mov     r11, r8
    shr     r11, 29
    xor     r8, r11
    inc     r9d
    cmp     r9d, 6
    jb      3b
    mov     r11, rax
    shr     r11, 20
    and     r11d, 2047
    mov     r12d, r13d
    shl     r12d, 11
    add     r11d, r12d
    and     rax, -16384
    and     r8d, 16383
    or      rax, r8
    mov     [rT + r11 * 8 + T_MEMO], rax
    inc     r13d
    cmp     r13d, 2
    jb      2b
    ret

    .p2align 4
// somebody has no pawns. eax = eval so far. push a bare king to the edge and bring ours closer, and with no
// pawns and not enough extra material to mate call it close to a draw. keeps rdx, rsi, rdi, r10
pawnless_\us:
    push    rdx
    push    rsi
    push    rdi
    push    r10
    cmp     byte ptr [rF + F_MADE], 0
    jne     1f
    push    rax
    call    make_board_\them
    pop     rax
1:  movzx   r8d, byte ptr [rF + F_CNT + 1]
    movzx   r9d, byte ptr [rF + F_CNT + 2]
    or      r8b, [rF + F_CNT + 3]   // white's pawns and pieces
    or      r9b, [rF + F_CNT + 4]   // black's
    mov     r10, [rF + F_BB + 40]
    mov     r11, r10
    and     r10, [rF + F_WHITE]
    and     r11, [rF + F_BLACK]
    tzcnt   r10, r10
    tzcnt   r11, r11                // kings
    test    r8d, r8d
    jz      2f
    test    r9d, r9d
    jnz     5f
    // black's king is bare
    mov     r12d, r11d
    mov     r13d, 1 - 2 * \us       // white to move likes it
    jmp     3f
2:  test    r9d, r9d
    jz      5f                      // two bare kings
    mov     r12d, r10d
    mov     r13d, 2 * \us - 1
3:  mov     ecx, r12d
    and     ecx, 7
    lea     ecx, [rcx + rcx - 7]
    ABS     ecx, edx
    shr     r12d, 3
    lea     r12d, [r12 + r12 - 7]
    ABS     r12d, edx
    cmp     ecx, r12d
    cmovl   ecx, r12d
    shr     ecx, 1                  // how near the edge
    mov     esi, r10d
    mov     edi, r11d
    and     esi, 7
    and     edi, 7
    sub     esi, edi
    ABS     esi, edx
    shr     r10d, 3
    shr     r11d, 3
    sub     r10d, r11d
    ABS     r10d, edx
    cmp     esi, r10d
    cmovl   esi, r10d               // how far apart
    mov     edx, 7
    sub     edx, esi
    lea     ecx, [rdx + rcx * 2]
    imul    ecx, ecx, 10            // 20 * edge + 10 * (7 - apart)
    imul    ecx, r13d
    add     eax, ecx
5:  // the stronger side
    mov     ecx, \them
    mov     edx, \us
    test    eax, eax
    cmovg   ecx, edx
    cmp     byte ptr [rF + rcx + F_CNT + 1], 0
    jne     9f
    mov     r8, [rF + rcx * 8 + F_WHITE]
    mov     r9, [rF + F_BB + 8]
    popcnt  r10, r9
    mov     r12, r9
    and     r12, r8
    popcnt  r12, r12                // its knights
    or      r9, [rF + F_BB + 16]
    xor     esi, esi                // its pieces' worth
    xor     edi, edi                // and the other side's
    MATERIAL r9, 300
    mov     r9, [rF + F_BB + 24]
    MATERIAL r9, 500
    mov     r9, [rF + F_BB + 32]
    MATERIAL r9, 900
    // two knights against nothing can't mate either
    cmp     esi, 600
    jne     6f
    cmp     r12d, 2
    jne     6f
    test    edi, edi
    jz      7f
6:  sub     esi, edi
    cmp     esi, 400
    jge     9f
7:  mov     ecx, eax
    shr     ecx, 29
    add     eax, ecx
    sar     eax, 3
9:  pop     r10
    pop     rdi
    pop     rsi
    pop     rdx
    ret

    .p2align 4
// eax = 1 if the side to move has no legal move. keeps rdx, rsi, rdi, r10
stuck_\us:
    push    rdx
    push    rsi
    push    rdi
    push    r10
    cmp     byte ptr [rF + F_MADE], 0
    jne     1f
    call    make_board_\them
1:  call    gen_\us
    xor     ecx, ecx
    test    eax, eax
    setz    cl
    mov     eax, ecx
    pop     r10
    pop     rdi
    pop     rsi
    pop     rdx
    ret

    .p2align 4
// eax = 1 if one move brings back a position from earlier in this search. a reversible move always changes
// the key by the same amount, so those differences are in a table. r8d = halfmoves. keeps rdx, rsi, rdi
upcoming_\us:
    mov     rcx, [rP + P_KEYP]
    mov     rax, [rF + F_KEY]
    PLY     r9d
    dec     r9d
    cmp     r8d, r9d
    cmovg   r8d, r9d                // how far back
    mov     r9d, 3
1:  cmp     r9d, r8d
    jg      8f
    mov     r10, [rcx - 24]
    xor     r10, rax
    mov     r11, r10
    shr     r11, 32
    movzx   r11d, r11w
    mov     r12d, r11d
    shr     r12d, 5
    mov     r12d, [rT + r12 * 4 + T_K + K_BLOOM]
    bt      r12d, r11d
    jc      3f
2:  add     r9d, 2
    sub     rcx, 16
    jmp     1b
8:  xor     eax, eax
    ret
3:  mov     r11d, r10d
    and     r11d, 8191
    cmp     r10, [rT + r11 * 8 + T_K + K_CUCKOO]
    je      4f
    mov     r11, r10
    shr     r11, 16
    and     r11d, 8191
    cmp     r10, [rT + r11 * 8 + T_K + K_CUCKOO]
    jne     2b
4:  cmp     byte ptr [rF + F_MADE], 0
    jne     5f
    push    rax
    push    rcx
    push    r8
    call    make_board_\them
    pop     r8
    pop     rcx
    pop     rax
5:  movzx   r11d, word ptr [rT + r11 * 2 + T_K + K_CMOVES]
    mov     r12d, r11d
    and     r12d, 63
    shr     r11d, 8
    mov     r13d, r12d
    shl     r13d, 9
    add     r13, rT
    mov     r13, [r13 + r11 * 8 + T_K + K_BETWEEN]
    mov     r14, [rF + F_WHITE]
    or      r14, [rF + F_BLACK]
    test    r13, r14
    jnz     2b
    // the piece has to be ours
    movzx   r12d, byte ptr [rF + r12 + F_SQ]
    movzx   r11d, byte ptr [rF + r11 + F_SQ]
    cmp     r12d, NO_PIECE
    cmove   r12d, r11d
    .if \us
    sub     r12d, 6
    .endif
    cmp     r12d, 6
    jae     2b
    mov     eax, 1
    ret

    .p2align 4
// the child after castling, en passant or a promotion: make its board and work out the rest from what changed.
// eax = the move
odd_child_\us:
    push    rax
    push    rF
    add     rF, FRAME
    add     rP, P_SIZE
    call    make_board_\us
    pop     r11                     // the parent
    pop     rax
    mov     r8d, eax
    mov     r9d, eax
    shr     eax, 12
    shr     r9d, 6
    and     r8d, 63                 // to
    and     r9d, 63                 // from
    and     eax, 15
    push    rax                     // flag
    mov     r14, [r11 + F_BASEKEY]
    mov     rsi, [r11 + F_PKEY]
    mov     r12, [r11 + F_NPK]
    mov     r13, [r11 + F_NPK + 8]
    mov     rdi, [r11 + F_CNT]
    // the squares it touched: two, the pawn taken en passant, or both of the rook's
    mov     r10d, r8d
    mov     edx, r8d
    cmp     eax, FL_EP
    jne     1f
    .if \us == 0
    sub     r10d, 8
    .else
    add     r10d, 8
    .endif
1:  cmp     eax, FL_CASTLE
    jne     2f
    lea     r10d, [r8 + 1]
    lea     edx, [r8 - 1]
    cmp     r8d, r9d
    ja      2f
    lea     r10d, [r8 - 2]
    lea     edx, [r8 + 1]
2:  CHANGED r8
    CHANGED r9
    cmp     r10d, r8d
    je      3f
    CHANGED r10
3:  cmp     edx, r8d
    je      4f
    CHANGED rdx
4:  mov     [rF + F_PKEY], rsi
    mov     [rF + F_NPK], r12
    mov     [rF + F_NPK + 8], r13
    mov     [rF + F_CNT], rdi
    // clock: castling is the only one that isn't a pawn move
    pop     rax
    mov     ecx, [r11 + F_HALF]
    xor     edx, edx
    inc     ecx
    cmp     eax, FL_CASTLE
    cmovne  ecx, edx
    movzx   edx, byte ptr [r11 + F_CAST]
    movzx   esi, byte ptr [rT + r8 + T_K + K_CM]
    xor     r14, [rT + rdx * 8 + T_K + K_ZCAST]
    and     sil, [rT + r9 + T_K + K_CM]
    and     edx, esi
    xor     r14, [rT + rdx * 8 + T_K + K_ZCAST]
    or      edx, (NO_SQ << 8) | (1 << 24)   // the board is there
    shl     rdx, 32
    or      rcx, rdx
    mov     [rF + F_HALF], rcx
    mov     rcx, [rP + P_KEYP]
    mov     edx, [r11 + F_DEXT]
    mov     [rF + F_KEY], r14
    mov     [rcx], r14
    mov     [rF + F_DEXT], rdx
    FETCH_LINE r14, rcx
    mov     [rF + F_LINE], r14
    mov     dword ptr [rP + P_READY], 0
    // is their king hit now
    mov     rsi, [rF + F_WHITE + 8 * \us]
    mov     rdi, [rF + F_WHITE + 8 * \them]
    mov     rax, [rF + F_BB + 40]
    and     rax, rdi
    tzcnt   rax, rax
    or      rdi, rsi
    mov     rcx, [rT + rax * 8 + T_K + K_PAWNW + 512 * \them]
    mov     rdx, [rT + rax * 8 + T_K + K_KNIGHT]
    and     rcx, [rF + F_BB]
    and     rdx, [rF + F_BB + 8]
    or      rcx, rdx
    mov     r8, [rF + F_BB + 16]
    mov     r9, [rF + F_BB + 24]
    or      r8, [rF + F_BB + 32]
    or      r9, [rF + F_BB + 32]
    SLIDER  r12, eax, rdi, 0, r13, r13d
    and     r12, r8
    or      rcx, r12
    SLIDER  r12, eax, rdi, 1, r13, r13d
    and     r12, r9
    or      rcx, r12
    test    rcx, rsi
    setnz   byte ptr [rF + F_CHECKED]
    mov     rF, r11
    sub     rP, P_SIZE
    ret

    .p2align 4
// a move cut off: reward it and punish the ones tried before it. uses everything
reward_\us:
    push    rT
    push    rP
    HISTORY_BONUS r8d, ecx
    mov     eax, [rP + P_WORD]
    inc     dword ptr [rP + P_CUT]
    test    eax, eax
    jns     5f
    movzx   ecx, ax
    mov     [rP + P_KILL], ecx
    // no move back there means a row nobody reads
    BACK    r9d, P_SIZE
    BACK    r10d, 2 * P_SIZE
    BACK    r11d, 4 * P_SIZE
    LOG_OPEN
    mov     [rT + r9 * 2 + T_COUNTER], cx
    shl     r9d, 11
    shl     r10d, 11
    shl     r11d, 11
    lea     r9, [rT + r9 + T_CONT]
    lea     r10, [rT + r10 + T_CONT]
    lea     r11, [rT + r11 + T_CONT]
    mov     edi, [rF + F_PKEY]
    and     edi, 1023
    shl     edi, 11
    lea     rdi, [rT + rdi + T_PAWNH]
    // one that kept beating searches meant to dismiss it earns more
    imul    esi, [rF + F_BEATS], 34
    add     esi, 30
    imul    esi, r8d
    shr     esi, 6
    mov     ecx, eax
    shr     eax, MV_PIDX
    and     ecx, 0xfff
    and     eax, 1023
    BUMP    rT + rcx * 2 + T_HIST + 8192 * \us, esi, add
    BUMP    rdi + rax * 2, esi, add
    BUMP    r9 + rax * 2, esi, add
    BUMP    r10 + rax * 2, esi, add
    BUMP    r11 + rax * 2, esi, add
    cmp     dword ptr [rF + F_QN], 0
    je      6f
    imul    esi, r8d, 92
    imul    rsi, rsi, 42949673      // over 100
    shr     rsi, 32
    xor     edx, edx
1:  mov     ecx, [rF + rdx * 4 + F_WORDS]
    mov     eax, ecx
    shr     eax, MV_PIDX
    and     ecx, 0xfff
    and     eax, 1023
    BUMP    rT + rcx * 2 + T_HIST + 8192 * \us, esi, sub
    BUMP    rdi + rax * 2, esi, sub
    BUMP    r9 + rax * 2, esi, sub
    BUMP    r10 + rax * 2, esi, sub
    BUMP    r11 + rax * 2, esi, sub
    inc     edx
    cmp     edx, [rF + F_QN]
    jb      1b
    jmp     6f
5:  // a capture. a plain promotion has no history
    LOG_OPEN
    mov     ecx, eax
    shr     ecx, MV_CAP
    shr     eax, MV_PIDX
    and     ecx, 15
    and     eax, 1023
    cmp     ecx, 12 - 6 * \them
    je      6f
    lea     eax, [rcx + rax * 8]
    BUMP    rT + rax * 2 + T_CAPH, r8d, add
6:  xor     edx, edx
    jmp     8f
7:  mov     eax, [rF + rdx * 4 + F_CTRIED]
    mov     ecx, eax
    shr     ecx, MV_CAP
    shr     eax, MV_PIDX
    and     ecx, 15
    and     eax, 1023
    lea     eax, [rcx + rax * 8]
    BUMP    rT + rax * 2 + T_CAPH, r8d, sub
    inc     edx
8:  cmp     edx, [rF + F_CN]
    jb      7b
    LOG_CLOSE
    ret

    .p2align 4
// \us made the quiet move in eax (from and to only), and nothing the other side tried was any good. r8d what that's
// worth. uses rax, rcx, r12 to r14
good_move_\us:
    push    rT
    push    rP
    mov     ecx, eax
    LOG_OPEN
    BUMP    rT + rcx * 2 + T_HIST + 8192 * \us, r8d, add
    LOG_CLOSE
    ret

    .p2align 4
// moves the stored errors part of the way toward what this search found. eax = its score. uses everything
learn_\us:
    push    rax
1:  mov     rax, [rF + F_NPK]
    mov     rcx, [rF + F_NPK + 8]
    mov     r8d, eax
    mov     r12d, ecx
    shr     r8d, 20
    shr     r12d, 20
    and     r8d, 2047
    and     r12d, 2047
    mov     r8, [rT + r8 * 8 + T_MEMO]
    mov     r12, [rT + r12 * 8 + T_MEMO + 16384]
    xor     rax, r8
    xor     rcx, r12
    or      rax, rcx
    test    rax, -16384
    jz      2f
    call    memo_\us
    jmp     1b
2:  and     r8d, 16383
    and     r12d, 16383
    mov     r14, [rT + T_LEARNED]
    lea     r9, [r14 + r8 * 2 + T_PCORR + 65536 * \us]
    lea     r10, [r14 + r12 * 2 + T_PCORR + 65536 * \us + 32768]
    // one missing: a slot nobody reads
    BACK    ecx, P_SIZE
    movzx   edx, word ptr [rP + P_WORD - 2 * P_SIZE + 2]
    xor     r8d, r8d
    and     edx, 1023
    cmp     ecx, NO_PIDX + 1
    sete    r8b
    mov     eax, 1
    cmp     edx, NO_PIDX
    cmovae  r8d, eax
    add     edx, r8d
    shl     ecx, 10
    add     ecx, edx
    lea     r11, [r14 + rcx * 2 + T_PAIR + T_PAIRSIDE * \us]
    mov     r8d, [rF + F_PKEY]
    and     r8d, 16383
    lea     r8, [r14 + r8 * 2 + T_CORR + 32768 * \us]
    // how far off the eval was, and how much of that the pawn table didn't know
    pop     rax
    mov     ecx, [rF + F_RAW]
    movsx   edx, word ptr [r8]
    imul    edx, edx, 17
    OVER_512 edx, esi
    add     edx, ecx
    mov     esi, eax
    sub     esi, ecx                // off by
    sub     eax, edx                // not known
    mov     ecx, 400
    cmp     esi, ecx
    cmovg   esi, ecx
    cmp     eax, ecx
    cmovg   eax, ecx
    mov     ecx, -400
    cmp     esi, ecx
    cmovl   esi, ecx
    cmp     eax, ecx
    cmovl   eax, ecx
    shl     esi, 4
    shl     eax, 4
    mov     edx, [rF + F_DEPTH]
    mov     ecx, 16
    inc     edx
    cmp     edx, ecx
    cmovg   edx, ecx
    LEARN   r9, eax
    LEARN   r10, eax
    LEARN   r11, eax
    LEARN   r8, esi
    ret
.endm

.macro ABS r, t
    mov     \t, \r
    neg     \t
    cmovns  \r, \t
.endm

// adds what's in the bitboard r at so much each to esi (in r8) and edi (not in r8). uses rcx, r13
.macro MATERIAL r, each
    mov     r13, \r
    and     r13, r8
    popcnt  rcx, \r
    popcnt  r13, r13
    sub     ecx, r13d
    imul    r13d, r13d, \each
    imul    ecx, ecx, \each
    add     esi, r13d
    add     edi, ecx
.endm

// piece * 64 + to of the move so many plies back, 769 if there was none
// from here to LOG_CLOSE rT is T_LEARNED and r15 the place for the next note. nothing of the thread's or ply's own is
// in reach. uses rdx, r12, r13
.macro LOG_OPEN
    mov     edx, [rT + T_LOGN]
    and     edx, 0x1ffff
    cmp     edx, 0x20000 - 1200     // more than one node ever writes
    jbe     91f
    call    log_wrap
91: lea     r15, [rT + rdx * 8 + T_LOG]
    mov     rT, [rT + T_LEARNED]
.endm
.macro LOG_CLOSE
    lea     rdx, [r15 - T_LOG]
    pop     rP
    pop     rT
    mov     rax, [rT + T_LOGN]
    sub     rdx, rT
    and     rax, -0x20000
    shr     edx, 3
    add     rax, rdx
    mov     [rT + T_LOGN], rax
.endm

.macro BACK r, plies
    movzx   \r, word ptr [rP + P_WORD - \plies + 2]
    xor     edx, edx
    and     \r, 1023
    cmp     \r, NO_PIDX
    sete    dl
    add     \r, edx
.endm

.macro LEARN at, target
    movsx   r12d, word ptr [\at]
    mov     r13d, \target
    sub     r13d, r12d
    imul    r13d, edx
    movsxd  r13, r13d
    imul    r13, r13, 28071682      // over 153 toward zero
    mov     r14, r13
    shr     r14, 63
    sar     r13, 32
    add     r13d, r14d
    add     r12d, r13d
    mov     [\at], r12w
.endm

// what a square held before and holds now, out of and into the keys and counts
.macro CHANGED sq
    movzx   eax, byte ptr [r11 + \sq + F_SQ]
    CHANGE_ONE \sq, sub
    movzx   eax, byte ptr [rF + \sq + F_SQ]
    CHANGE_ONE \sq, add
.endm
.macro CHANGE_ONE sq, op
    \op     rdi, [rT + rax * 8 + T_K + K_DCNT]
    mov     ecx, eax
    shl     ecx, 6
    add     rcx, \sq
    mov     rcx, [rT + rcx * 8 + T_K + K_ZOB]
    xor     r14, rcx
    test    eax, eax
    jz      6f
    cmp     eax, 6
    je      6f
    jb      5f
    xor     r13, rcx                // black's piece, or nothing
    jmp     7f
5:  xor     r12, rcx                // white's
    jmp     7f
6:  xor     rsi, rcx                // a pawn
7:
.endm

    .p2align 4
// the end of the log: fill it up with notes that mean nothing and go on at the start. edx where we are, 0 after.
// uses r12
log_wrap:
1:  mov     dword ptr [rT + rdx * 8 + T_LOG], T_SPARE
    mov     dword ptr [rT + rdx * 8 + T_LOG + 4], 0
    inc     edx
    cmp     edx, 0x20000
    jb      1b
    mov     r12, [rT + T_LOGN]
    or      r12, 0x1ffff
    inc     r12
    mov     [rT + T_LOGN], r12
    xor     edx, edx
    ret

    HELPERS 0, 1
    HELPERS 1, 0

    QS      qz_0, 0, 1, 0
    QS      qz_1, 1, 0, 0
    NODE    zw_0, 0, 1, 0, 0, qz_0, zw_0
    NODE    zw_1, 1, 0, 0, 0, qz_1, zw_1
    NODE    zx_0, 0, 1, 0, 1, qz_0, zw_0
    NODE    zx_1, 1, 0, 0, 1, qz_1, zw_1
    QS      qp_0, 0, 1, 1
    QS      qp_1, 1, 0, 1
    NODE    pv_0, 0, 1, 1, 0, qp_0, zw_0
    NODE    pv_1, 1, 0, 1, 0, qp_1, zw_1

// ---------------------------------------------------------------- the root
// think(rdi = thread, rsi = nothing, edx = depth to stop after). the root's state and board are in the first
// frame after the empty one and its key in place. eax = the score. a helper goes on until the main thread is
// done, a ply ahead of it if its number is odd
#define W_DEPTH rsp + 0
#define W_LAST rsp + 4      // stop after this one
#define W_SCORE rsp + 8
#define W_LO rsp + 12
#define W_HI rsp + 16
#define W_WIDTH rsp + 20
#define W_HIGHS rsp + 24    // fail highs in a row
#define W_SIDE rsp + 28
    .p2align 4
    .globl  C(think)
C(think):
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 40
    mov     rT, rdi
    mov     [W_LAST], edx
    lea     rF, [rT + T_FRAMES + FRAME]
    lea     rP, [rT + T_PLY0]
    mov     dword ptr [rT + T_LEFT], TICK
    mov     qword ptr [rT + T_TOTAL], 0
    mov     [rT + T_ABORTSP], rsp
    // killers and the counts of nodes under each root move start over
    lea     rax, [rT + T_PLY0]
    mov     ecx, 128
1:  mov     dword ptr [rax + P_KILL], 0
    add     rax, P_SIZE
    dec     ecx
    jnz     1b
    lea     rdi, [rT + T_ROOTN]
    mov     ecx, 4096
    xor     eax, eax
    cld
    rep stosq
    mov     dword ptr [rF + F_DEXT], 0
    mov     [rP + P_FRAME], rF
    movzx   eax, byte ptr [rF + F_SIDE]
    mov     [W_SIDE], eax
    call    root_values
    mov     eax, 1
    mov     dword ptr [W_SCORE], 0
    mov     [W_DEPTH], eax
2:  // a small window around the last score, wider whenever the result lands outside it
    mov     r8d, -INF
    mov     r9d, INF
    mov     dword ptr [W_WIDTH], 25
    mov     eax, [W_DEPTH]
    mov     [rT + T_ITER], eax
    cmp     eax, 4
    jl      3f
    mov     eax, [W_SCORE]
    lea     ecx, [rax - 25]
    add     eax, 25
    cmp     ecx, r8d
    cmovg   r8d, ecx
    cmp     eax, r9d
    cmovl   r9d, eax
3:  mov     [W_LO], r8d
    mov     [W_HI], r9d
    mov     dword ptr [W_HIGHS], 0
4:  mov     eD, [W_DEPTH]
    mov     eax, 1
    sub     eD, [W_HIGHS]
    cmp     eD, eax
    cmovl   eD, eax
    mov     eA, [W_LO]
    mov     eB, [W_HI]
    mov     eFL, 2
    lea     rF, [rT + T_FRAMES]
    lea     rP, [rT + T_PLY0 - P_SIZE]
    cmp     dword ptr [W_SIDE], 0
    jne     5f
    call    pv_0
    jmp     6f
5:  call    pv_1
6:  cmp     eax, [W_LO]
    jle     7f
    cmp     eax, [W_HI]
    jge     8f
    // done with this depth
    mov     edx, eax
    mov     ecx, [W_DEPTH]
    mov     [W_SCORE], edx
    mov     [rT + T_SCORE], edx
    mov     [rT + T_ROOTDEPTH], ecx
    cmp     dword ptr [rT + T_ID], 0
    jne     iterate_stopped
12: mov     rax, [rT + T_REPORT]
    test    rax, rax
    jz      1f
    mov     rdi, rT
    mov     esi, ecx
    vzeroupper
    call    rax                     // report(thread, depth, score)
    test    eax, eax
    jnz     10f
1:  mov     eax, [W_DEPTH]
    inc     eax
11: mov     [W_DEPTH], eax
    cmp     eax, [W_LAST]
    jle     2b
    jmp     10f
7:  mov     eax, [W_LO]
    mov     ecx, -INF
    sub     eax, [W_WIDTH]
    cmp     eax, ecx
    cmovl   eax, ecx
    mov     [W_LO], eax
    mov     dword ptr [W_HIGHS], 0
    jmp     9f
8:  mov     eax, [W_HI]
    mov     ecx, INF
    add     eax, [W_WIDTH]
    cmp     eax, ecx
    cmovg   eax, ecx
    mov     [W_HI], eax
    inc     dword ptr [W_HIGHS]     // it's usually just confirming, a bit shallower will do
9:  imul    eax, [W_WIDTH], 194
    mov     ecx, 100
    xor     edx, edx
    div     ecx
    mov     [W_WIDTH], eax
    jmp     4b

iterate_stopped:                    // the stack is where think left it, wherever we came from
    cmp     dword ptr [rT + T_ID], 0
    je      10f
    // a helper takes the next depth nobody is done with
    lea     rcx, [rip + C(shared)]
    cmp     dword ptr [rcx + E_STOPALL], 0
    jne     10f
    mov     eax, [W_DEPTH]
    mov     edx, [rcx + E_DONE]
    test    edx, edx                // around the score that came with it
    jz      1f
    mov     r8d, [rcx + E_SCORE]
    mov     [W_SCORE], r8d
1:
    cmp     eax, edx
    cmovl   eax, edx
    inc     eax
    jmp     11b
10: mov     rax, [rT + T_TOTAL]
    mov     ecx, [rT + T_LEFT]
    add     rax, TICK
    sub     rax, rcx
    mov     dword ptr [rT + T_LEFT], TICK
    mov     [rT + T_TOTAL], rax
    mov     eax, [rT + T_SCORE]
    vzeroupper
    add     rsp, 40
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
