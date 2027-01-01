// Every legal move of the node at rF with its ordering score, in the original's order (ties go to the
// earlier one). gen_ makes them all, caps_ only captures and promotions.
//
// All of their attacks are worked out once. That gives the squares our pieces are in danger on, what our
// king may touch, whether castling is legal and most exchange checks. The moves go out as words, then the
// history part of the scores is added eight moves at a time.
//
// One copy of the code does both colours, 8 KB less of it to keep in the first cache. What differs between them
// is in a record of constants that's copied into the frame first.
//
// Leaves the number of moves in eax and F_LIMIT, the captures and promotions in F_CAPS. Uses every register
// but rT, rF, rP.

#include "defs.inc"

    RODATA
    .p2align 5
index_first:
    .long   255, 254, 253, 252, 251, 250, 249, 248
eights:
    .long   8, 8, 8, 8, 8, 8, 8, 8
word_mask:
    .long   0x8000ffff, 0x8000ffff, 0x8000ffff, 0x8000ffff, 0x8000ffff, 0x8000ffff, 0x8000ffff, 0x8000ffff
.macro WEIGHTS name, a, b
\name:
    .rept 8
    .short  \a, \b
    .endr
.endm
    WEIGHTS w_butterfly_pawn, 43, 57
    WEIGHTS w_last, 0, 87
    WEIGHTS w_second, 0, 79
    WEIGHTS w_fourth, 0, 68
score_hash:
    .long   1000000, 1000000, 1000000, 1000000, 1000000, 1000000, 1000000, 1000000
score_counter:
    .long   85000, 85000, 85000, 85000, 85000, 85000, 85000, 85000
score_killer:
    .long   90000, 90000, 90000, 90000, 90000, 90000, 90000, 90000
no_move_keys:
    .long   0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000
    .p2align 4
hundreds:   .byte 1, 3, 3, 5, 9, 0, 1, 3, 3, 5, 9, 0, 0, 0, 0, 0        // what a piece is worth
taken:      .byte 1, 3, 3, 5, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0        // and one that's taken
four_31:    .long 31, 31, 31, 31
four_3:     .long 3, 3, 3, 3
four_5:     .long 5, 5, 5, 5
four_255:   .long 255, 255, 255, 255
four_row:   .long 0x1ff8, 0x1ff8, 0x1ff8, 0x1ff8
four_1000:  .long 1000, 1000, 1000, 1000
four_base:  .long 100000 - 256000, 100000 - 256000, 100000 - 256000, 100000 - 256000
four_lost:  .long 200000, 200000, 200000, 200000
four_hash:  .long 1000000 << 8, 1000000 << 8, 1000000 << 8, 1000000 << 8
not_a:      .quad 0xfefefefefefefefe
not_h:      .quad 0x7f7f7f7f7f7f7f7f
not_ab:     .quad 0xfcfcfcfcfcfcfcfc
not_gh:     .quad 0x3f3f3f3f3f3f3f3f

// us, them: words that only need squares, a type and what's captured added
.macro SIDE us, them
    .set    rec_pawn, (\us * 6 * 64) << MV_PIDX
    .set    rec_word, rec_pawn + ((12 - 6 * \them) << MV_CAP) + (1 << 31)
    .set    rec_up, 8 - 16 * \us
    .long   rec_word                                    // G_WORD
    .long   rec_word - (rec_up << 6)                        // G_PUSH
    .long   rec_word - (rec_up << 7) + (FL_DOUBLE << 12)    // G_PUSH2
    .long   rec_pawn + ((12 - 6 * \them) << MV_CAP) - (rec_up << 6)    // G_PROMO
    .long   rec_pawn - ((rec_up - 1) << 6)                  // G_WEST
    .long   rec_pawn - ((rec_up + 1) << 6)                  // G_EAST
    .long   rec_pawn + (FL_EP << 12)                    // G_EPW
    .long   rec_word + ((5 * 64) << MV_PIDX) + (FL_CASTLE << 12) + (6 + 56 * \us) * 65537 + ((4 + 56 * \us) << 6)  // G_OO
    .long   rec_word + ((5 * 64) << MV_PIDX) + (FL_CASTLE << 12) + (2 + 56 * \us) * 65537 + ((4 + 56 * \us) << 6)  // G_OOO
    .long   6 * \them                               // G_THEM6
    .long   7 + 48 * \us                            // G_ROL, how far to turn the board for a capture toward a
    .long   7 + 48 * \them                          // G_ROLT
    .long   \us                                     // G_SIDE
    .long   3 << (2 * \us)                          // G_RIGHTS
    .long   56 * \us                                // G_HOME
    .long   768 * \us                               // where our half of a history row starts
    .quad   0xff << (56 - 56 * \us)                 // G_LAST, where pawns promote
    .quad   0xff0000 << (24 * \us)                  // G_THIRD, where a second step starts from
    .quad   0, 0
.endm
    .p2align 5
sides:
    SIDE    0, 1
    SIDE    1, 0
#define SIDE_SIZE 96

    .text

#define THREAT_ESCAPE 8250
#define THREAT_ENTER 16876
#define ATTACK_BONUS 4125

// what a set of knights attacks. uses rax, rcx, rdx
.macro KNIGHTS out, from
    mov     rax, \from
    mov     rcx, \from
    mov     rdx, \from
    shr     rax, 1
    shr     rcx, 2
    and     rax, [rip + not_h]
    and     rcx, [rip + not_gh]
    lea     \out, [rdx + rdx]
    shl     rdx, 2
    and     \out, [rip + not_a]
    and     rdx, [rip + not_ab]
    or      rax, \out               // one file away
    or      rcx, rdx                // two
    mov     \out, rax
    mov     rdx, rcx
    shl     rax, 16
    shr     \out, 16
    shl     rcx, 8
    shr     rdx, 8
    or      \out, rax
    or      rcx, rdx
    or      \out, rcx
.endm

// what a set of pawns attacks, ecx how far this colour's turn for a capture toward a. uses t
.macro PAWNS out, t
    rol     \out, cl
    mov     \t, \out
    rol     \out, 2
    and     \t, [rip + not_h]
    and     \out, [rip + not_a]
    or      \out, \t
.endm

// the union of what every piece in rax attacks. uses rcx, rdx, r12
.macro SLIDERS into, kind
    test    rax, rax
    jz      2f
1:  tzcnt   rcx, rax
    BLSR    rax, rax
    SLIDER  r12, ecx, r14, \kind, rdx, edx
    or      \into, r12
    test    rax, rax
    jnz     1b
2:
.endm

// pieces that are the only thing between a king and a slider that would hit it. rcx king square, r8 and r9
// sliders by diagonal and straight, r14 blockers. uses rax, rcx, rdx
.macro SOLE_BLOCKERS out
    xor     \out, \out
    mov     eax, ecx
    shl     eax, 5
    mov     rdx, [rT + rax + T_K + K_LINES]
    or      rdx, [rT + rax + T_K + K_LINES + 8]
    and     r8, rdx
    mov     rdx, [rT + rax + T_K + K_LINES + 16]
    or      rdx, [rT + rax + T_K + K_LINES + 24]
    and     r9, rdx
    or      r8, r9
    jz      2f
    shl     ecx, 9
1:  tzcnt   rax, r8
    lea     rdx, [rT + rcx]
    mov     rax, [rdx + rax * 8 + T_K + K_BETWEEN]
    and     rax, r14
    BLSR    rdx, rax                // more than one is no pin. none can't be, that'd be check
    mov     edx, 0
    cmovnz  rax, rdx
    or      \out, rax
    BLSR    r8, r8
    jnz     1b
2:
.endm

// one quiet move to a square of r8: the word without the to square is in r10d, the score so far in r11d,
// what it is when landing in one of the G_M sets in G_S
.macro QUIET a, b, c
    mov     edx, r11d
    .if \a
    test    rcx, [rF + G_M2]
    cmovnz  edx, [rF + G_S2]
    .endif
    .if \b
    test    rcx, [rF + G_M3]
    cmovnz  edx, [rF + G_S3]
    .endif
    .if \c
    test    rcx, [rF + G_M4]
    cmovnz  edx, [rF + G_S4]
    .endif
    imul    eax, eax, 0x10001
    mov     [rsi + KEYGAP], edx
    add     eax, r10d
    mov     [rsi], eax
    add     rsi, 4
.endm

// the moves of one piece to the squares in r8. captures go out like the others and get put right afterwards
.macro EMIT a, b, c
    test    r8, r8
    jz      9f
    mov     r12, r8
    mov     r9, rsi
1:  tzcnt   rax, r8
    .if \a | \b | \c
    BLSI    rcx, r8
    .endif
    BLSR    r8, r8
    QUIET   \a, \b, \c
    test    r8, r8
    jnz     1b
    mov     r8, r12
    and     r8, [rF + F_THEM]
    jz      9f
    call    put_right
9:
.endm

// one capture to eax of the piece whose word is r10d. uses rcx, rdx
.macro CAPTURE
    movzx   edx, byte ptr [rF + rax + F_SQ]
    mov     ecx, r10d
    sub     edx, [rF + G_THEM6]
    imul    eax, eax, 0x10001
    and     ecx, 0x03ffffff
    shl     edx, MV_CAP
    add     ecx, eax
    mov     rax, rsi
    add     ecx, edx
    sub     rax, rF
    shr     eax, 2
    sub     eax, F_WORDS / 4
    mov     [rdi], al
    inc     rdi
    mov     [rsi], ecx
    add     rsi, 4
.endm

// the captures r8 among the squares r12 a piece went to, its first move is at r9, its word in r10d. uses rax,
// rcx, rdx, r8, r11
.macro PUT_RIGHT
    .p2align 4
put_right:
1:  tzcnt   rax, r8
#ifdef NOBMI
    mov     ecx, eax
    mov     r11, -1
    shl     r11, cl
    not     r11
    and     r11, r12
#else
    bzhi    r11, r12, rax
#endif
    popcnt  r11, r11                // how many come before it
    BLSR    r8, r8
    movzx   edx, byte ptr [rF + rax + F_SQ]
    mov     ecx, r10d
    sub     edx, [rF + G_THEM6]
    imul    eax, eax, 0x10001
    and     ecx, 0x03ffffff
    shl     edx, MV_CAP
    add     ecx, eax
    lea     rax, [r9 + r11 * 4]
    add     ecx, edx
    mov     [rax], ecx
    sub     rax, rF
    shr     eax, 2
    sub     eax, F_WORDS / 4
    mov     [rdi], al
    inc     rdi
    test    r8, r8
    jnz     1b
    ret
.endm

.macro EMIT_CAPTURES
    test    r8, r8
    jz      9f
1:  tzcnt   rax, r8
    BLSR    r8, r8
    CAPTURE
    test    r8, r8
    jnz     1b
9:
.endm

// quiet pawn moves to the squares in r8. what is the word without squares
.macro EMIT_PUSHES what
    test    r8, r8
    jz      9f
1:  tzcnt   rax, r8
    BLSI    rcx, r8
    BLSR    r8, r8
    xor     edx, edx
    test    rcx, [rF + G_M4]
    mov     ecx, ATTACK_BONUS
    cmovnz  edx, ecx
    imul    eax, eax, 0x10041
    mov     [rsi + KEYGAP], edx
    add     eax, [rF + \what]
    mov     [rsi], eax
    add     rsi, 4
    test    r8, r8
    jnz     1b
9:
.endm

// pawn captures (cap 1) or pushes that promote (cap 0) to r8. promo 1 makes the four pieces of each
.macro EMIT_PAWN_TAKES what, cap, promo
    test    r8, r8
    jz      9f
1:  tzcnt   rax, r8
    BLSR    r8, r8
    imul    ecx, eax, 0x10041
    add     ecx, [rF + \what]
    .if \cap
    movzx   edx, byte ptr [rF + rax + F_SQ]
    sub     edx, [rF + G_THEM6]
    shl     edx, MV_CAP
    add     ecx, edx
    .endif
    mov     rax, rsi
    sub     rax, rF
    shr     eax, 2
    sub     eax, F_WORDS / 4
    .if \promo
    imul    eax, eax, 0x01010101
    add     eax, 0x03020100         // four list positions in a row
    mov     [rdi], eax
    add     rdi, 4
    lea     eax, [rcx + (7 << 12)]  // queen, knight, rook, bishop
    lea     edx, [rcx + (4 << 12)]
    mov     [rsi], eax
    mov     [rsi + 4], edx
    lea     eax, [rcx + (6 << 12)]
    lea     edx, [rcx + (5 << 12)]
    mov     [rsi + 8], eax
    mov     [rsi + 12], edx
    add     rsi, 16
    .else
    mov     [rdi], al
    inc     rdi
    mov     [rsi], ecx
    add     rsi, 4
    .endif
    test    r8, r8
    jnz     1b
9:
.endm

// their attacks, check squares, pins: everything about the position the moves and their scores need. leaves
// the blockers in r14, our king's square in rcx and their attacks in rax. rax the record of whose move it is
    .p2align 5
analyze:
    vmovdqa ymm0, [rax]
    vmovdqa ymm1, [rax + 32]
    vmovdqa ymm2, [rax + 64]
    mov     ecx, [rax + G_SIDE - G_REC]
    vmovdqa [rF + G_REC], ymm0
    vmovdqa [rF + G_REC + 32], ymm1
    vmovdqa [rF + G_REC + 64], ymm2
    mov     rdi, [rF + rcx * 8 + F_WHITE]
    xor     ecx, 1
    mov     rsi, [rF + rcx * 8 + F_WHITE]
    mov     ecx, [rax + G_ROLT - G_REC]
    mov     [rF + F_US], rdi
    mov     [rF + F_THEM], rsi
    mov     r14, rsi
    or      r14, rdi
    mov     [rF + F_OCC], r14

    mov     r8, [rF + F_BB]
    mov     r13, [rF + F_BB + 8]
    and     r8, rsi
    and     r13, rsi
    PAWNS   r8, rax
    KNIGHTS r9, r13
    xor     r11, r11
    xor     r10, r10
    mov     rax, [rF + F_BB + 16]
    and     rax, rsi
    SLIDERS r11, 0
    mov     rax, [rF + F_BB + 24]
    and     rax, rsi
    SLIDERS r10, 1
    or      r9, r11                 // knights and bishops
    or      r11, r10                // sliders
    mov     [rF + F_PA], r8
    mov     [rF + F_MA], r9
    mov     [rF + F_RA], r10
    mov     rax, [rF + F_BB + 32]
    and     rax, rsi
    jz      8f
7:  tzcnt   rcx, rax
    BLSR    rax, rax
    shl     ecx, 5
    mov     edx, ecx
    SLIDER_AT r12, r14, 0, rdx
    SLIDER_AT r13, r14, 1, rcx
    or      r11, r12
    or      r11, r13
    test    rax, rax
    jnz     7b
8:  mov     rcx, [rF + F_BB + 40]
    mov     rdx, rcx
    and     rcx, rsi
    and     rdx, rdi
    tzcnt   rcx, rcx                // their king
    tzcnt   rdx, rdx                // ours
    mov     [rF + F_EKSQ], cl
    mov     [rF + F_KSQ], dl
    or      r8, r9
    or      r8, r11
    or      r8, [rT + rcx * 8 + T_K + K_KING]
    mov     [rF + F_AT], r8
    mov     [rF + F_SL], r11

    // what this node's moves do to the kings' view of the board
    mov     r9d, [rF + G_SIDE]
    mov     r10d, r9d
    shl     r10d, 8
    add     r10, rT
    mov     eax, [r10 + rdx * 4 + T_K + K_KVX]
    mov     [rP + r9 * 4 + P_VIEW], eax
    xor     r9d, 1
    xor     r10, 256                // rT is 1 MB aligned
    mov     eax, [r10 + rcx * 4 + T_K + K_KVX]
    mov     [rP + r9 * 4 + P_VIEW], eax
    mov     [rP + P_FRAME], rF

    // where our pieces give check
    shl     r9d, 9
    add     r9, rT
    mov     rax, [r9 + rcx * 8 + T_K + K_PAWNW]
    mov     r8, [rT + rcx * 8 + T_K + K_KNIGHT]
    mov     [rF + F_CS], rax
    mov     [rF + F_CS + 8], r8
    mov     eax, ecx
    shl     eax, 5
    mov     r8d, eax
    SLIDER_AT r10, r14, 0, rax
    SLIDER_AT r11, r14, 1, r8
    mov     [rF + F_CS + 16], r10
    mov     [rF + F_CS + 24], r11
    or      r10, r11
    mov     [rF + F_CS + 32], r10
    mov     qword ptr [rF + F_CS + 40], 0

    // the key every move starts from, and the squares that touch a castling right
    mov     rax, [rF + F_KEY]
    movzx   r8d, byte ptr [rF + F_EP]
    xor     rax, [rT + T_K + K_ZSIDE]
    cmp     r8d, NO_SQ
    je      1f
    and     r8d, 7
    xor     rax, [rT + r8 * 8 + T_K + K_ZEP]
1:  mov     [rF + F_BASEKEY], rax
    movzx   r8d, byte ptr [rF + F_CAST]
    mov     rax, [rT + r8 * 8 + T_K + K_RSQ]
    mov     [rF + F_RIGHTS], rax

    mov     r8, [rF + F_BB + 32]
    mov     r9, r8
    or      r8, [rF + F_BB + 16]
    or      r9, [rF + F_BB + 24]
    mov     r10, r8
    mov     r11, r9
    and     r10, rsi                // theirs, for the pins
    and     r11, rsi
    and     r8, rdi
    and     r9, rdi
    mov     r13, rdx
    SOLE_BLOCKERS r12
    and     r12, rdi
    mov     [rF + F_DB], r12
    mov     r8, r10
    mov     r9, r11
    mov     rcx, r13
    SOLE_BLOCKERS r12
    and     r12, rdi
    mov     [rF + F_PIN], r12
    mov     rcx, r13
    mov     rax, [rF + F_AT]
    ret

// r8 only along the pin if the piece on r9 has one
.macro ALONG_PIN
    mov     rax, [rF + F_PIN]
    bt      rax, r9
    jnc     1f
    movzx   eax, byte ptr [rF + F_KSQ]
    shl     eax, 9
    add     rax, rT
    and     r8, [rax + r9 * 8 + T_K + K_LINE]
1:
.endm

// the next of our pieces of this type out of G_LEFT: its square in r9, its word in r10d
.macro NEXT_PIECE type
    mov     rax, [rF + G_LEFT]
    tzcnt   r9, rax
    BLSR    rax, rax
    mov     [rF + G_LEFT], rax
    mov     r10d, r9d
    shl     r10d, 6
    add     r10d, (\type * 64) << MV_PIDX
    add     r10d, [rF + G_WORD]
.endm

// squares from where a slider of this kind hits one of the bigger pieces in G_BIG. uses rax, rcx, rdx, r12
.macro HITS into, kind
    xor     \into, \into
    mov     rax, [rF + G_BIG]
    SLIDERS \into, \kind
.endm
// where the slider on r9 can go to hit one. it may be on such a square already, then moving along that line
// still hits it, so look again without it in the way
.macro HITS_FROM_HERE into, kind
    mov     \into, [rF + G_HIT]
    bt      \into, r9
    jnc     3f
    btc     r14, r9
    HITS    \into, \kind
    bts     r14, r9
3:
.endm

// the scores of a piece that starts at r11d: worse on squares they'd take it on, better where it hits something
.macro LANDING_SCORES
    lea     eax, [r11 - 2 * THREAT_ENTER]
    lea     edx, [r11 + ATTACK_BONUS]
    mov     [rF + G_S2], eax
    mov     [rF + G_S4], edx
.endm

.macro GEN caps, name
    .p2align 6
    .globl  \name\()_0, \name\()_1
\name\()_1:
    lea     rax, [rip + sides + SIDE_SIZE]
    jmp     10f
    .p2align 5
\name\()_0:
    lea     rax, [rip + sides]
10:
    call    analyze
    .if \caps == 0
    LIST_DUE
gen_body:
    movzx   ecx, byte ptr [rF + F_KSQ]
    mov     rax, [rF + F_AT]
    mov     r14, [rF + F_OCC]
    .endif

    lea     rsi, [rF + F_WORDS]
    lea     rdi, [rF + F_CAPPOS]
    mov     r13, -1                 // where the other pieces may land
    .if \caps == 0
    cmp     byte ptr [rF + F_CHECKED], 0
    jne     80f
    .endif
20: mov     [rF + F_MASK], r13
    .if \caps
    mov     r13, [rF + F_THEM]
    .else
    mov     rdx, [rF + F_US]
    not     rdx
    and     r13, rdx
    .endif

    // king. rcx its square, rax what they attack
    ANDN    r8, rax, [rT + rcx * 8 + T_K + K_KING]
    mov     r10d, ecx
    shl     r10d, 6
    add     r10d, (5 * 64) << MV_PIDX
    add     r10d, [rF + G_WORD]
    .if \caps
    and     r8, r13
    EMIT_CAPTURES
    .else
    and     r8, rdx
    mov     rax, [rF + F_PA]
    xor     r11d, r11d
    mov     edx, THREAT_ESCAPE
    bt      rax, rcx
    cmovc   r11d, edx
    EMIT    0, 0, 0
    .endif

    // knights. a pinned one can't move at all
    mov     rax, [rF + F_BB + 8]
    and     rax, [rF + F_US]
    mov     rcx, [rF + F_PIN]
    ANDN    rdx, rcx, rax
    jz      30f
    mov     [rF + G_LEFT], rdx
    .if \caps == 0
    // landing squares from where a knight hits a rook or queen
    mov     r8, [rF + F_BB + 24]
    or      r8, [rF + F_BB + 32]
    and     r8, [rF + F_THEM]
    KNIGHTS r12, r8
    mov     rax, [rF + F_PA]
    mov     [rF + G_M2], rax
    ANDN    rcx, rax, r12
    mov     [rF + G_M4], rcx
    .endif
23: NEXT_PIECE 1
    mov     r8, [rT + r9 * 8 + T_K + K_KNIGHT]
    and     r8, r13
    .if \caps
    EMIT_CAPTURES
    .else
    mov     rax, [rF + F_PA]
    xor     r11d, r11d
    mov     edx, 2 * THREAT_ESCAPE
    bt      rax, r9
    cmovc   r11d, edx
    LANDING_SCORES
    EMIT    1, 0, 1
    .endif
    cmp     qword ptr [rF + G_LEFT], 0
    jne     23b
30:
    // bishops
    mov     rax, [rF + F_BB + 16]
    and     rax, [rF + F_US]
    jz      40f
    mov     [rF + G_LEFT], rax
    .if \caps == 0
    mov     rax, [rF + F_BB + 24]
    or      rax, [rF + F_BB + 32]
    and     rax, [rF + F_THEM]
    mov     [rF + G_BIG], rax
    HITS    r8, 0
    mov     [rF + G_HIT], r8
    mov     rax, [rF + F_PA]
    mov     [rF + G_M2], rax
    .endif
33: NEXT_PIECE 2
    SLIDER  r8, r9d, r14, 0, rcx, ecx
    and     r8, r13
    ALONG_PIN
    .if \caps
    EMIT_CAPTURES
    .else
    HITS_FROM_HERE r11, 0
    mov     rax, [rF + F_PA]
    ANDN    rcx, rax, r11
    mov     [rF + G_M4], rcx
    xor     r11d, r11d
    mov     edx, 2 * THREAT_ESCAPE
    bt      rax, r9
    cmovc   r11d, edx
    LANDING_SCORES
    EMIT    1, 0, 1
    .endif
    cmp     qword ptr [rF + G_LEFT], 0
    jne     33b
40:
    // rooks
    mov     rax, [rF + F_BB + 24]
    and     rax, [rF + F_US]
    jz      50f
    mov     [rF + G_LEFT], rax
    .if \caps == 0
    mov     rax, [rF + F_BB + 32]
    and     rax, [rF + F_THEM]
    mov     [rF + G_BIG], rax
    HITS    r8, 1
    mov     [rF + G_HIT], r8
    mov     rax, [rF + F_PA]
    ANDN    rcx, rax, [rF + F_MA]
    mov     [rF + G_M2], rax
    mov     [rF + G_M3], rcx
    .endif
43: NEXT_PIECE 3
    SLIDER  r8, r9d, r14, 1, rcx, ecx
    and     r8, r13
    ALONG_PIN
    .if \caps
    EMIT_CAPTURES
    .else
    HITS_FROM_HERE r11, 1
    mov     rax, [rF + F_PA]
    mov     rdx, [rF + G_M3]
    ANDN    rcx, rax, r11
    mov     r12d, THREAT_ESCAPE
    ANDN    rax, rdx, rcx
    mov     [rF + G_M4], rax
    mov     rax, [rF + F_PA]
    xor     r11d, r11d
    bt      rdx, r9
    cmovc   r11d, r12d
    mov     edx, 2 * THREAT_ESCAPE
    bt      rax, r9
    cmovc   r11d, edx
    LANDING_SCORES
    lea     eax, [r11 - THREAT_ENTER]
    mov     [rF + G_S3], eax
    EMIT    1, 1, 1
    .endif
    cmp     qword ptr [rF + G_LEFT], 0
    jne     43b
50:
    // queens
    mov     rax, [rF + F_BB + 32]
    and     rax, [rF + F_US]
    jz      60f
    mov     [rF + G_LEFT], rax
    .if \caps == 0
    mov     rcx, [rF + F_MA]
    or      rcx, [rF + F_RA]
    mov     rax, [rF + F_PA]
    ANDN    rdx, rax, rcx
    mov     [rF + G_M2], rax
    mov     [rF + G_M3], rdx
    .endif
53: NEXT_PIECE 4
    mov     ecx, r9d
    shl     ecx, 5
    mov     edx, ecx
    SLIDER_AT r8, r14, 0, rcx
    SLIDER_AT rax, r14, 1, rdx
    or      r8, rax
    and     r8, r13
    ALONG_PIN
    .if \caps
    EMIT_CAPTURES
    .else
    mov     rdx, [rF + G_M3]
    mov     rax, [rF + F_PA]
    mov     r12d, THREAT_ESCAPE
    xor     r11d, r11d
    bt      rdx, r9
    cmovc   r11d, r12d
    mov     edx, 2 * THREAT_ESCAPE
    bt      rax, r9
    cmovc   r11d, edx
    LANDING_SCORES
    lea     eax, [r11 - THREAT_ENTER]
    mov     [rF + G_S3], eax
    EMIT    1, 1, 0
    .endif
    cmp     qword ptr [rF + G_LEFT], 0
    jne     53b
60:
    // pawns, all at once. r9 single pushes, r10 double pushes, r11 and r12 captures toward a and h
    mov     r13, [rF + F_BB]
    and     r13, [rF + F_US]
    jz      69f
    mov     rdx, [rF + F_PIN]
    mov     ecx, [rF + G_ROL]
    ANDN    rax, rdx, r13           // free ones
    PAWN_STEPS r9, r11, r12
    and     rdx, r13
    jnz     70f
61: mov     rax, [rF + F_MASK]
    mov     rdx, r14
    not     rdx
    and     r9, rdx
    .if \caps == 0
    mov     r10, [rF + G_THIRD]
    and     r10, r9
    rol     r10, cl
    rol     r10, 1
    and     r10, rdx
    and     r10, rax
    .endif
    and     r9, rax
    and     rax, [rF + F_THEM]
    and     r11, rax
    and     r12, rax
    .if \caps == 0
    // where a pawn hits a piece
    mov     rax, [rF + F_BB]
    mov     ecx, [rF + G_ROLT]
    or      rax, [rF + F_BB + 40]
    ANDN    rdx, rax, [rF + F_THEM]
    PAWNS   rdx, rax
    mov     [rF + G_M4], rdx
    .endif
    mov     rax, r9
    or      rax, r11
    or      rax, r12
    test    rax, [rF + G_LAST]
    jnz     76f
    .if \caps == 0
    mov     r8, r9
    EMIT_PUSHES G_PUSH
    mov     r8, r10
    EMIT_PUSHES G_PUSH2
    .endif
    mov     r8, r11
    EMIT_PAWN_TAKES G_WEST, 1, 0
    mov     r8, r12
    EMIT_PAWN_TAKES G_EAST, 1, 0
68: cmp     byte ptr [rF + F_EP], NO_SQ
    jne     74f
69:
    .if \caps == 0
    movzx   eax, byte ptr [rF + F_CAST]
    and     eax, [rF + G_RIGHTS]
    jnz     78f
    .endif
79:
    // how many, and how many of them aren't quiet
    sub     rsi, rF
    sub     rdi, rF
    shr     esi, 2
    sub     edi, F_CAPPOS
    sub     esi, F_WORDS / 4
    mov     [rF + F_CAPS], edi
    mov     [rF + F_LIMIT], esi
    mov     [rF + F_SCAN], esi
    mov     eax, esi
    jz      99f
    .if \caps == 0
    cmp     esi, edi
    je      90f
    SCORE_QUIETS
    .endif
90: // nothing past the end may look like a move
    mov     eax, [rF + F_LIMIT]
    vmovdqa ymm0, [rip + no_move_keys]
    lea     rax, [rF + rax * 4 + F_KEYS]
    vmovdqu [rax], ymm0
    vmovdqu [rax + 32], ymm0
    .if \caps == 0
    // up to where a pick may read, six vectors from the last move on
    lea     rcx, [rF + F_KEYS + 264 * 4 - 32]
    .irp    i, 64, 96, 128, 160, 192
    lea     rdx, [rax + \i]
    cmp     rdx, rcx
    cmova   rdx, rcx
    vmovdqu [rdx], ymm0
    .endr
    .endif
    jmp     score_captures
99: ret

70: // pinned pawns one by one, each target has to stay on the pin. rdx has them
    movzx   r8d, byte ptr [rF + F_KSQ]
    shl     r8d, 9
    add     r8, rT
71: tzcnt   r10, rdx
    BLSI    rax, rdx
    mov     r10, [r8 + r10 * 8 + T_K + K_LINE]
    mov     [rF + G_BIG], r11
    mov     [rF + G_HIT], r12
    mov     [rF + G_M2], r9
    PAWN_STEPS r9, r11, r12
    and     r9, r10
    and     r11, r10
    and     r12, r10
    or      r9, [rF + G_M2]
    or      r11, [rF + G_BIG]
    or      r12, [rF + G_HIT]
    BLSR    rdx, rdx
    jnz     71b
    jmp     61b

76: // some of them promote. squares go up from a1, so that's last for white and first for black
    cmp     dword ptr [rF + G_SIDE], 0
    jne     77f
    .if \caps == 0
    NEAR    r9
    EMIT_PUSHES G_PUSH
    .endif
    FAR     r9
    EMIT_PAWN_TAKES G_PROMO, 0, 1
    .if \caps == 0
    mov     r8, r10
    EMIT_PUSHES G_PUSH2
    .endif
    NEAR    r11
    EMIT_PAWN_TAKES G_WEST, 1, 0
    FAR     r11
    EMIT_PAWN_TAKES G_WEST, 1, 1
    NEAR    r12
    EMIT_PAWN_TAKES G_EAST, 1, 0
    FAR     r12
    EMIT_PAWN_TAKES G_EAST, 1, 1
    jmp     68b
77: FAR     r9
    EMIT_PAWN_TAKES G_PROMO, 0, 1
    .if \caps == 0
    NEAR    r9
    EMIT_PUSHES G_PUSH
    mov     r8, r10
    EMIT_PUSHES G_PUSH2
    .endif
    FAR     r11
    EMIT_PAWN_TAKES G_WEST, 1, 1
    NEAR    r11
    EMIT_PAWN_TAKES G_WEST, 1, 0
    FAR     r12
    EMIT_PAWN_TAKES G_EAST, 1, 1
    NEAR    r12
    EMIT_PAWN_TAKES G_EAST, 1, 0
    jmp     68b

74: // en passant, rare and full of odd cases: take both pawns off and see if anything hits our king
    cmp     qword ptr [rF + F_MASK], 0
    je      69b                     // two checkers, only the king moves
    movzx   r9d, byte ptr [rF + F_EP]
    mov     r8d, [rF + G_SIDE]
    xor     r8d, 1
    shl     r8d, 9
    add     r8, rT
    mov     r8, [r8 + r9 * 8 + T_K + K_PAWNW]
    and     r8, r13
75: test    r8, r8
    jz      69b
    tzcnt   r10, r8
    BLSR    r8, r8
    mov     r11d, r9d
    xor     r11d, 8                 // the pawn it takes
    mov     r12, r14
    btc     r12, r10
    btc     r12, r9
    btc     r12, r11                // the board afterwards
    movzx   ecx, byte ptr [rF + F_KSQ]
    mov     rax, [rF + F_BB]
    btr     rax, r11
    mov     edx, [rF + G_SIDE]
    shl     edx, 9
    add     rdx, rT
    and     rax, [rdx + rcx * 8 + T_K + K_PAWNW]
    mov     rdx, [rT + rcx * 8 + T_K + K_KNIGHT]
    and     rdx, [rF + F_BB + 8]
    or      rax, rdx
    mov     [rF + G_M3], rax
    shl     ecx, 5
    mov     r11d, ecx
    SLIDER_AT rax, r12, 0, rcx
    SLIDER_AT rdx, r12, 1, r11
    mov     rcx, [rF + F_BB + 16]
    or      rcx, [rF + F_BB + 32]
    and     rax, rcx
    mov     rcx, [rF + F_BB + 24]
    or      rcx, [rF + F_BB + 32]
    and     rdx, rcx
    or      rax, rdx
    or      rax, [rF + G_M3]
    test    rax, [rF + F_THEM]
    jnz     75b
    mov     ecx, r9d
    mov     eax, r9d
    shl     ecx, 16
    shl     r10d, 6
    add     ecx, eax
    add     ecx, r10d
    add     ecx, [rF + G_EPW]
    mov     rax, rsi
    sub     rax, rF
    shr     eax, 2
    sub     eax, F_WORDS / 4
    mov     [rdi], al
    inc     rdi
    mov     [rsi], ecx
    add     rsi, 4
    jmp     75b

    .if \caps == 0
78: // castling: nothing in between, king not in check now or on the way. eax our rights
    cmp     byte ptr [rF + F_CHECKED], 0
    jne     79b
    mov     ecx, [rF + G_HOME]
    mov     r8, [rF + F_AT]
    mov     rdx, r14
    or      r8, rdx
    shr     r8, cl
    shr     rdx, cl
    test    eax, 5
    jz      1f
    test    r8d, 0x60
    jnz     1f
    mov     ecx, [rF + G_OO]
    mov     dword ptr [rsi + KEYGAP], 0
    mov     [rsi], ecx
    add     rsi, 4
1:  test    eax, 10
    jz      79b
    test    r8d, 0x0c
    jnz     79b
    test    edx, 0x02
    jnz     79b
    mov     ecx, [rF + G_OOO]
    mov     dword ptr [rsi + KEYGAP], 0
    mov     [rsi], ecx
    add     rsi, 4
    jmp     79b

80: // in check: who does it. rcx our king, rax what they attack
    mov     r11, rax
    mov     r8d, [rF + G_SIDE]
    shl     r8d, 9
    add     r8, rT
    mov     r8, [r8 + rcx * 8 + T_K + K_PAWNW]
    mov     r9, [rT + rcx * 8 + T_K + K_KNIGHT]
    and     r8, [rF + F_BB]
    and     r9, [rF + F_BB + 8]
    or      r8, r9
    mov     eax, ecx
    shl     eax, 5
    mov     edx, eax
    SLIDER_AT r9, r14, 0, rax
    SLIDER_AT r10, r14, 1, rdx
    mov     rax, [rF + F_BB + 16]
    mov     rdx, [rF + F_BB + 24]
    or      rax, [rF + F_BB + 32]
    or      rdx, [rF + F_BB + 32]
    and     r9, rax
    and     r10, rdx
    or      r9, r10
    and     r8, [rF + F_THEM]
    and     r9, [rF + F_THEM] // the sliders among them
    or      r8, r9
    // the king can't step back along a slider's line either
    mov     r12d, ecx
    shl     r12d, 9
    add     r12, rT
81: test    r9, r9
    jz      82f
    tzcnt   rax, r9
    BLSR    r9, r9
    mov     rdx, [r12 + rax * 8 + T_K + K_LINE]
    btr     rdx, rax
    or      r11, rdx
    jmp     81b
82: // the others have to take it or step in between, against two nothing helps
    tzcnt   rax, r8
    mov     r13, [r12 + rax * 8 + T_K + K_BETWEEN]
    or      r13, r8
    BLSR    r8, r8
    mov     edx, 0
    cmovnz  r13, rdx
    mov     rax, r11
    jmp     20b
    .endif
.endm

// from the pawns in rax: a step ahead, and what they'd take toward a and h. ecx as for PAWNS
.macro PAWN_STEPS push, west, east
    mov     \push, rax
    mov     \west, rax
    mov     \east, rax
    and     \west, [rip + not_a]
    and     \east, [rip + not_h]
    rol     \push, cl
    rol     \west, cl
    rol     \east, cl
    rol     \push, 1
    rol     \east, 2
.endm

// r8 = the pawns of a set that don't promote, or do
.macro NEAR set
    mov     rax, [rF + G_LAST]
    ANDN    r8, rax, \set
.endm
.macro FAR set
    mov     r8, [rF + G_LAST]
    and     r8, \set
.endm

// one move's five history numbers into lane k of the registers starting at x: from-to, then pawn structure and
// the three earlier moves by piece and square. the last four rows are read two bytes early, so that the number
// ends up in the top half
.macro HISTORY_LOAD k, x0, x1, x2, x3, x4, at
    movzx   eax, word ptr [rsi + 4 * \at]
    movzx   ecx, word ptr [rsi + 4 * \at + 2]
    and     eax, 0xfff
    and     ecx, 1023
    .if \k == 0
    vmovd   \x0, dword ptr [r8 + rax * 2]
    vmovd   \x1, dword ptr [r9 + rcx * 2]
    vmovd   \x2, dword ptr [r10 + rcx * 2]
    vmovd   \x3, dword ptr [r11 + rcx * 2]
    vmovd   \x4, dword ptr [r12 + rcx * 2]
    .else
    vpinsrd \x0, \x0, dword ptr [r8 + rax * 2], \k
    vpinsrd \x1, \x1, dword ptr [r9 + rcx * 2], \k
    vpinsrd \x2, \x2, dword ptr [r10 + rcx * 2], \k
    vpinsrd \x3, \x3, dword ptr [r11 + rcx * 2], \k
    vpinsrd \x4, \x4, dword ptr [r12 + rcx * 2], \k
    .endif
.endm

// over 64 toward zero, added to ymm10
.macro ADD_64TH x
    vpsrad  ymm11, \x, 31
    vpsrld  ymm11, ymm11, 26
    vpaddd  \x, \x, ymm11
    vpsrad  \x, \x, 6
    vpaddd  ymm10, ymm10, \x
.endm

// history for the quiet moves, eight at a time. captures get a meaningless number here, theirs comes after
.macro SCORE_QUIETS
    mov     r13, [rT + T_LEARNED]
    mov     r8d, [rF + G_SIDE]
    shl     r8d, 13
    lea     r8, [r13 + r8 + T_HIST]
    mov     eax, [rF + F_PKEY]
    and     eax, 1023
    shl     eax, 11
    lea     r9, [r13 + rax + T_PAWNH - 2]
    movzx   ecx, word ptr [rP + P_WORD - P_SIZE + 2]
    movzx   edx, word ptr [rP + P_WORD - 2 * P_SIZE + 2]
    movzx   eax, word ptr [rP + P_WORD - 4 * P_SIZE + 2]
    and     ecx, 1023
    and     edx, 1023
    and     eax, 1023
    mov     r10d, ecx
    shl     r10d, 11
    shl     edx, 11
    shl     eax, 11
    lea     r10, [r13 + r10 + T_CONT - 2]
    lea     r11, [r13 + rdx + T_CONT - 2]
    lea     r12, [r13 + rax + T_CONT - 2]
    // the hash move, the move that answered this last time, and the one that worked next door
    movzx   eax, word ptr [rF + F_TTD]
    movzx   ecx, word ptr [rF + F_OLD + 2]
    movzx   edx, word ptr [rF + F_OLD]
    or      eax, MV_QUIET
    or      ecx, MV_QUIET
    or      edx, MV_QUIET
    vmovd   xmm12, eax
    vmovd   xmm13, ecx
    vmovd   xmm14, edx
    vpbroadcastd ymm12, xmm12
    vpbroadcastd ymm13, xmm13
    vpbroadcastd ymm14, xmm14
    vmovdqa ymm15, [rip + index_first]
    lea     rsi, [rF + F_WORDS]
    mov     edi, [rF + F_LIMIT]
1:  HISTORY_LOAD 0, xmm0, xmm1, xmm2, xmm3, xmm4, 0
    HISTORY_LOAD 1, xmm0, xmm1, xmm2, xmm3, xmm4, 1
    HISTORY_LOAD 2, xmm0, xmm1, xmm2, xmm3, xmm4, 2
    HISTORY_LOAD 3, xmm0, xmm1, xmm2, xmm3, xmm4, 3
    HISTORY_LOAD 0, xmm5, xmm6, xmm7, xmm8, xmm9, 4
    HISTORY_LOAD 1, xmm5, xmm6, xmm7, xmm8, xmm9, 5
    HISTORY_LOAD 2, xmm5, xmm6, xmm7, xmm8, xmm9, 6
    HISTORY_LOAD 3, xmm5, xmm6, xmm7, xmm8, xmm9, 7
    vinserti128 ymm0, ymm0, xmm5, 1
    vinserti128 ymm1, ymm1, xmm6, 1
    vinserti128 ymm2, ymm2, xmm7, 1
    vinserti128 ymm3, ymm3, xmm8, 1
    vinserti128 ymm4, ymm4, xmm9, 1
    vpblendw ymm0, ymm0, ymm1, 0xaa
    vpmaddwd ymm0, ymm0, [rip + w_butterfly_pawn]
    vpmaddwd ymm2, ymm2, [rip + w_last]
    vpmaddwd ymm3, ymm3, [rip + w_second]
    vpmaddwd ymm4, ymm4, [rip + w_fourth]
    vmovdqa ymm10, [rsi + KEYGAP]
    ADD_64TH ymm0
    ADD_64TH ymm2
    ADD_64TH ymm3
    ADD_64TH ymm4
    vmovdqa ymm1, [rsi]
    vpand   ymm1, ymm1, [rip + word_mask]
    vpcmpeqd ymm2, ymm1, ymm14
    vpcmpeqd ymm3, ymm1, ymm13
    vpcmpeqd ymm4, ymm1, ymm12
    vpblendvb ymm10, ymm10, [rip + score_killer], ymm2
    vpblendvb ymm10, ymm10, [rip + score_counter], ymm3
    vpblendvb ymm10, ymm10, [rip + score_hash], ymm4
    vpslld  ymm10, ymm10, 8
    vpor    ymm10, ymm10, ymm15
    vpsubd  ymm15, ymm15, [rip + eights]
    vmovdqa [rsi + KEYGAP], ymm10
    add     rsi, 32
    sub     edi, 8
    jg      1b
.endm

// most valuable victim first, then what's worked before. the ones that lose material go behind the quiets
    PUT_RIGHT

// that's four at a time without a branch. only what has to be played out and promotions are looked at one by one
#define NOWHERE 223     // no list is that long. what's left over of a four goes there
    .macro  THEIRS_AT x, board, half, low
    vmovddup \x, qword ptr [rF + \board]
    vpermilps \x, \x, \half
    vpsllvd \x, \x, \low
    .endm
    .p2align 5
score_captures:
    mov     ecx, [rF + F_CAPS]
    test    ecx, ecx
    jz      9f
    lea     rax, [rF + F_CAPPOS]
    mov     dword ptr [rax + rcx], NOWHERE * 0x01010101
    mov     dword ptr [rF + 4 * NOWHERE + F_WORDS], 5 << 22
    mov     [rF + G_LEFT], ecx
    mov     [rF + G_CAPS], rax
1:  movzx   r8d, byte ptr [rax]
    movzx   r9d, byte ptr [rax + 1]
    movzx   r10d, byte ptr [rax + 2]
    movzx   r11d, byte ptr [rax + 3]
    vmovd   xmm0, dword ptr [rF + r8 * 4 + F_WORDS]
    vpinsrd xmm0, xmm0, [rF + r9 * 4 + F_WORDS], 1
    vpinsrd xmm0, xmm0, [rF + r10 * 4 + F_WORDS], 2
    vpinsrd xmm0, xmm0, [rF + r11 * 4 + F_WORDS], 3
    // is a square on a board: its half by bit 5, then the square to the top
    vmovdqa xmm4, [rip + four_31]
    vpsrld  xmm1, xmm0, 5
    vpandn  xmm2, xmm0, xmm4        // where it goes
    vpsrld  xmm3, xmm0, 6
    vpsrld  xmm5, xmm0, 11
    vpandn  xmm3, xmm3, xmm4        // where it comes from
    THEIRS_AT xmm6, F_AT, xmm1, xmm2
    THEIRS_AT xmm7, F_SL, xmm5, xmm3
    THEIRS_AT xmm8, F_RA, xmm1, xmm2
    THEIRS_AT xmm9, F_MA, xmm1, xmm2
    THEIRS_AT xmm10, F_PA, xmm1, xmm2
    vpor    xmm6, xmm6, xmm7
    vpsrad  xmm6, xmm6, 31          // something of theirs gets there, or past where it left
    // how much it's short if they take it back for free, in hundreds
    vpsrld  xmm11, xmm0, MV_CAP
    vpsrld  xmm12, xmm0, 22
    vmovdqa xmm13, [rip + taken]
    vmovdqa xmm14, [rip + hundreds]
    vpshufb xmm13, xmm13, xmm11
    vpshufb xmm14, xmm14, xmm12
    vpsubd  xmm14, xmm14, xmm13     // the three upper bytes are the same in both
    vpand   xmm14, xmm14, xmm6
    // more than their cheapest attacker costs: lost
    vpxor   xmm4, xmm4, xmm4
    vpcmpgtd xmm5, xmm14, [rip + four_5]
    vpcmpgtd xmm6, xmm14, [rip + four_3]
    vpcmpgtd xmm7, xmm14, xmm4      // short at all is by two at least
    vpand   xmm8, xmm8, xmm5
    vpand   xmm9, xmm9, xmm6
    vpand   xmm10, xmm10, xmm7
    vpor    xmm8, xmm8, xmm9
    vpor    xmm8, xmm8, xmm10
    vpsrad  xmm8, xmm8, 31
    // its history
    vpsrld  xmm12, xmm0, 13
    vpand   xmm12, xmm12, [rip + four_row]
    vpaddd  xmm12, xmm12, xmm11
    vmovq   rax, xmm12
    vpextrq rcx, xmm12, 1
    mov     rsi, [rT + T_LEARNED]
    mov     edx, eax
    shr     rax, 32
    mov     edi, ecx
    shr     rcx, 32
    vpinsrw xmm1, xmm4, word ptr [rsi + rdx * 2 + T_CAPH], 1
    vpinsrw xmm1, xmm1, word ptr [rsi + rax * 2 + T_CAPH], 3
    vpinsrw xmm1, xmm1, word ptr [rsi + rdi * 2 + T_CAPH], 5
    vpinsrw xmm1, xmm1, word ptr [rsi + rcx * 2 + T_CAPH], 7
    vpsrad  xmm1, xmm1, 16
    vpsrld  xmm2, xmm1, 30          // a quarter of it toward zero
    vpaddd  xmm1, xmm1, xmm2
    vpsrad  xmm1, xmm1, 2
    // all together
    vpmaddwd xmm13, xmm13, [rip + four_1000]    // 256 too many from its second byte
    vpand   xmm3, xmm8, [rip + four_lost]
    vpaddd  xmm1, xmm1, xmm13
    vpaddd  xmm1, xmm1, [rip + four_base]
    vpsubd  xmm1, xmm1, xmm3
    vmovd   xmm2, r8d               // the earlier one of two alike
    vpinsrd xmm2, xmm2, r9d, 1
    vpinsrd xmm2, xmm2, r10d, 2
    vpinsrd xmm2, xmm2, r11d, 3
    vpxor   xmm2, xmm2, [rip + four_255]
    vpslld  xmm1, xmm1, 8
    vpor    xmm1, xmm1, xmm2
    // the hash move goes first
    vpbroadcastw xmm3, word ptr [rF + F_TTD]
    vpor    xmm2, xmm2, [rip + four_hash]
    vpcmpeqw xmm3, xmm3, xmm0
    vpslld  xmm3, xmm3, 16
    vpsrad  xmm3, xmm3, 16
    vpblendvb xmm1, xmm1, xmm2, xmm3
    vmovd   dword ptr [rF + r8 * 4 + F_KEYS], xmm1
    vpextrd dword ptr [rF + r9 * 4 + F_KEYS], xmm1, 1
    vpextrd dword ptr [rF + r10 * 4 + F_KEYS], xmm1, 2
    vpextrd dword ptr [rF + r11 * 4 + F_KEYS], xmm1, 3
    // short, but not by more than they have to give, or a promotion
    vpslld  xmm0, xmm0, 17
    vpandn  xmm7, xmm8, xmm7
    vpor    xmm7, xmm7, xmm0
    vpandn  xmm7, xmm3, xmm7
    vmovmskps eax, xmm7
    test    eax, eax
    jnz     4f
2:  mov     rax, [rF + G_CAPS]
    add     rax, 4
    mov     [rF + G_CAPS], rax
    sub     dword ptr [rF + G_LEFT], 4
    jg      1b
    mov     dword ptr [rF + 4 * NOWHERE + F_KEYS], 0x80000000
9:  mov     eax, [rF + F_LIMIT]
    ret

3:  // on with the next of these four
    mov     eax, [rF + G_S2]
    BLSR    rax, rax
    jz      2b
4:  mov     [rF + G_S2], eax
    tzcnt   ecx, eax
    add     rcx, [rF + G_CAPS]
    movzx   r14d, byte ptr [rcx]
    mov     eax, [rF + r14 * 4 + F_WORDS]
    mov     [rF + G_FROM], r14d
    mov     ecx, eax
    mov     r8d, eax
    shr     ecx, MV_CAP
    shr     r8d, 22
    and     ecx, 15
    and     r8d, 15
    mov     r9d, [rT + rcx * 4 + T_K + K_TAKEN]
    test    eax, 1 << 14
    jnz     5f
    mov     r8d, [rT + r8 * 4 + T_K + K_VALS]
    mov     r10d, eax
    sub     r8d, r9d
    mov     r9d, eax
    shr     r10d, 6
    and     r9d, 63
    and     r10d, 63
    call    see_rest
    mov     r14d, [rF + G_FROM]
    dec     eax                     // 0, or -1 if it fails
    and     eax, 200000 << 8
    sub     [rF + r14 * 4 + F_KEYS], eax
    jmp     3b
5:  // promotions: what it turns into counts too, and that's what the other side takes back
    mov     r8d, eax
    shr     r8d, 12
    and     r8d, 3
    mov     r8d, [rT + r8 * 4 + T_K + K_VALS + 4]
    mov     r13d, r8d
    cmp     ecx, 6                  // takes nothing
    jae     7f
    mov     r10d, eax
    shr     r10d, MV_PIDX
    and     r10d, 1023
    lea     r10d, [rcx + r10 * 8]
    mov     r13, [rT + T_LEARNED]
    movsx   r13d, word ptr [r13 + r10 * 2 + T_CAPH]
    mov     r11d, r13d
    shr     r11d, 30
    add     r13d, r11d
    sar     r13d, 2
    lea     r11d, [r9 + r9 * 4]
    lea     r13d, [r13 + r11 * 2]
    add     r13d, r8d
    mov     ecx, 100000
    cmp     r9d, r8d
    jge     8f
7:  mov     [rF + G_S3], r13d
    xor     edx, edx
    call    see_0
    mov     r13d, [rF + G_S3]
    mov     r14d, [rF + G_FROM]
    mov     ecx, 100000
    mov     edx, -100000
    test    eax, eax
    cmovz   ecx, edx
8:  add     r13d, ecx
    mov     ecx, 255
    shl     r13d, 8
    sub     ecx, r14d
    or      r13d, ecx
    mov     [rF + r14 * 4 + F_KEYS], r13d
    jmp     3b

    GEN     0, gen
    GEN     1, caps

// only what's needed to make a move
    .globl  ana_0, ana_1, late
    .p2align 4
ana_0:
    lea     rax, [rip + sides]
    jmp     analyze
    .p2align 4
ana_1:
    lea     rax, [rip + sides + SIDE_SIZE]
    jmp     analyze

// the list of a node that only had its hash move so far, just as it would have been when it was due
    .p2align 4
late:
    call    roll_back
    call    gen_body
    // the hash move has been searched already: it leaves the list the way a pick would have done it
    mov     ecx, [rF + F_LATE]
    mov     eax, [rF + F_LIMIT]
    vmovd   xmm0, ecx
    lea     rsi, [rF + F_WORDS]
    vpbroadcastd ymm0, xmm0
    lea     rdi, [rsi + rax * 4]
1:  cmp     rsi, rdi
    jae     3f                      // can't happen with one thread
    vpcmpeqd ymm1, ymm0, [rsi]
    add     rsi, 32
    vmovmskps eax, ymm1
    test    eax, eax
    jz      1b
    tzcnt   eax, eax
    lea     rsi, [rsi + rax * 4 - 32]
    mov     eax, [rF + F_WORDS]
    mov     edx, [rF + F_KEYS]
    mov     [rsi], eax
    mov     eax, [rsi + KEYGAP]
    and     edx, 0xffffff00
    movzx   eax, al                 // the low byte says where in the list it is
    or      edx, eax
    mov     [rsi + KEYGAP], edx
    mov     [rF + F_WORDS], ecx
    mov     dword ptr [rF + F_KEYS], 0x80000000
    mov     [rF + F_CTRIED], ecx    // the generator uses that place
    shr     ecx, 31
    dec     ecx
    add     [rF + F_CAPS], ecx
3:  mov     dword ptr [rF + F_LATE], 0
    // and the history as it is now
    mov     rcx, [rF + F_LOG0]
    mov     rdx, [rT + T_LOGN]
    cmp     rcx, rdx
    je      9f
    cmp     dword ptr [rT + T_SMP], 0
    jne     9f
    mov     r8, [rT + T_LEARNED]
1:  mov     eax, ecx
    inc     rcx
    and     eax, 0x1ffff
    mov     r9d, [rT + rax * 8 + T_LOG]
    movzx   r10d, word ptr [rT + rax * 8 + T_LOG + 4]
    movzx   r11d, word ptr [r8 + r9]
    mov     [r8 + r9], r10w
    mov     [rT + rax * 8 + T_LOG + 4], r11w
    cmp     rcx, rdx
    jne     1b
9:  ret

// the history as it was when this node's list was due: every number changed since trades places with the one noted
// for it, newest first. with several threads there's no such moment to go back to
    .p2align 4
roll_back:
    mov     rcx, [rF + F_LOG0]
    mov     rdx, [rT + T_LOGN]
    cmp     rcx, rdx
    je      9f
    cmp     dword ptr [rT + T_SMP], 0
    jne     9f
    mov     r8, [rT + T_LEARNED]
1:  dec     rdx
    mov     eax, edx
    and     eax, 0x1ffff
    mov     r9d, [rT + rax * 8 + T_LOG]
    movzx   r10d, word ptr [rT + rax * 8 + T_LOG + 4]
    movzx   r11d, word ptr [r8 + r9]
    mov     [r8 + r9], r10w
    mov     [rT + rax * 8 + T_LOG + 4], r11w
    cmp     rdx, rcx
    jne     1b
9:  ret
