// The net, one position at a time, in one pass.
//
// An eval kernel walks both halves once. For each block of 32 pairs it adds the move's delta to the parent's
// values, stores the child's, clips and multiplies the pairs and feeds them straight to the second layer, all in
// registers. A half that's already up to date ("p") skips the delta and the store.
//
//   rax rcx r8   side to move's half: parent values, delta, child values
//   r13          the other half's delta
//   r14          from the end of the first half's values to the start of the other's
//   r12          this piece count's entry of net_table
//   returns the eval in eax, keeps rdx, rsi, rdi, r9 to r11

// more sums than this and there are only registers left for the second way to make pairs
#ifndef WIDEST
#define WIDEST 10
#endif

// small layers' offsets inside a bucket
#define SM_L1B 13312
#define SM_L2B 13440
#define SM_L3W 13568
#define SM_L3B 13632
#define SM_L2W 13696

    RODATA
    .p2align 5
k_ones:     .rept 16
            .short 1
            .endr
k_255:      .rept 16
            .short 255
            .endr
k_16384:    .rept 16
            .short 16384
            .endr
k_8192:     .rept 16
            .short 8192
            .endr
k_zero:     .rept 16
            .short 0
            .endr
    .text

// the child's values, for its own children
.macro KEEPV off, y
    vmovdqa [r8 + \off], \y
.endm

// 32 values of each side of a block's pairs, clipped to bytes: a in ymm13, b in ymm14
.macro CLIP_d off
    vmovdqa ymm13, [rax + \off]
    vmovdqa ymm15, [rax + \off + 32]
    vpaddw  ymm13, ymm13, [rcx + \off]
    vpaddw  ymm15, ymm15, [rcx + \off + 32]
    KEEPV   \off, ymm13
    KEEPV   \off + 32, ymm15
    vpackuswb ymm13, ymm13, ymm15
    vmovdqa ymm14, [rax + \off + 64]
    vmovdqa ymm15, [rax + \off + 96]
    vpaddw  ymm14, ymm14, [rcx + \off + 64]
    vpaddw  ymm15, ymm15, [rcx + \off + 96]
    KEEPV   \off + 64, ymm14
    KEEPV   \off + 96, ymm15
    vpackuswb ymm14, ymm14, ymm15
.endm
.macro CLIP_p off
    vmovdqa ymm13, [rax + \off]
    vmovdqa ymm14, [rax + \off + 64]
    vpackuswb ymm13, ymm13, [rax + \off + 32]
    vpackuswb ymm14, ymm14, [rax + \off + 96]
.endm

// the move's own weights instead of a column: the piece where it lands, minus where it was (q), minus what it took (c)
.macro WEIGHTS mode, x, off
    vpaddw  \x, \x, [rcx + \off]
    vpsubw  \x, \x, [rdx + \off]
    .ifc \mode,c
    vpsubw  \x, \x, [rsi + \off]
    .endif
.endm
.macro CLIP_W mode, off
    vmovdqa ymm13, [rax + \off]
    vmovdqa ymm15, [rax + \off + 32]
    WEIGHTS \mode, ymm13, \off
    WEIGHTS \mode, ymm15, \off + 32
    KEEPV   \off, ymm13
    KEEPV   \off + 32, ymm15
    vpackuswb ymm13, ymm13, ymm15
    vmovdqa ymm14, [rax + \off + 64]
    vmovdqa ymm15, [rax + \off + 96]
    WEIGHTS \mode, ymm14, \off + 64
    WEIGHTS \mode, ymm15, \off + 96
    KEEPV   \off + 64, ymm14
    KEEPV   \off + 96, ymm15
    vpackuswb ymm14, ymm14, ymm15
.endm
.macro CLIP_q off
    CLIP_W  q, \off
.endm
.macro CLIP_c off
    CLIP_W  c, \off
.endm

// a * b / 512 rounded, 0 to 127, in ymm13: the high byte of a * b, plus 1, halved
.macro PAIRS mode, off
    CLIP_\mode \off
    vpunpcklbw ymm15, ymm12, ymm13
    vpunpckhbw ymm13, ymm12, ymm13
    vpunpcklbw ymm11, ymm14, ymm12
    vpunpckhbw ymm14, ymm14, ymm12
    vpmulhuw ymm15, ymm15, ymm11
    vpmulhuw ymm13, ymm13, ymm14
    vpackuswb ymm13, ymm15, ymm13
    vpavgb  ymm13, ymm13, ymm12
.endm

// the same with only three registers
.macro PRODUCT_d x, y, off
    vmovdqa \x, [rax + \off]
    vmovdqa \y, [rax + \off + 64]
    vpaddw  \x, \x, [rcx + \off]
    vpaddw  \y, \y, [rcx + \off + 64]
    KEEPV   \off, \x
    KEEPV   \off + 64, \y
    PRODUCT \x, \y
.endm
.macro PRODUCT_W mode, x, y, off
    vmovdqa \x, [rax + \off]
    vmovdqa \y, [rax + \off + 64]
    WEIGHTS \mode, \x, \off
    WEIGHTS \mode, \y, \off + 64
    KEEPV   \off, \x
    KEEPV   \off + 64, \y
    PRODUCT \x, \y
.endm
.macro PRODUCT_q x, y, off
    PRODUCT_W q, \x, \y, \off
.endm
.macro PRODUCT_c x, y, off
    PRODUCT_W c, \x, \y, \off
.endm
.macro PRODUCT_p x, y, off
    vmovdqa \x, [rax + \off]
    vmovdqa \y, [rax + \off + 64]
    PRODUCT \x, \y
.endm
.macro PRODUCT x, y
    vpmaxsw \x, \x, [rip + k_zero]
    vpminsw \x, \x, [rip + k_255]
    vpminsw \y, \y, [rip + k_255]
    vpsllw  \x, \x, 6
    vpmulhrsw \x, \x, \y            // below zero gets clipped by the pack
.endm
.macro PAIRS3 mode, off
    PRODUCT_\mode ymm13, ymm15, \off
    PRODUCT_\mode ymm14, ymm15, \off + 32
    vpackuswb ymm13, ymm13, ymm14
.endm

// how the second layer adds up. KIND 0: 16 bit sums, after eight blocks (as much as they can take, tools/net.py) into
// 32 bits. 1 and 2: straight into 32 bits with one instruction, its vex form (alder lake, zen 5) or its evex form
// (zen 4). 3: the same the long way, to check that on a cpu without it
.set KIND, 0
.macro DOT i, at
    .if KIND == 0
    vpmaddubsw ymm14, ymm13, [r12 + \at + 32 * \i]
    vpaddw  ymm\i, ymm\i, ymm14
    .elseif KIND == 1
    {vex} vpdpbusd ymm\i, ymm13, [r12 + \at + 32 * \i]
    .elseif KIND == 2
    {evex} vpdpbusd ymm\i, ymm13, [r12 + \at + 32 * \i]
    .else
    vpmaddubsw ymm14, ymm13, [r12 + \at + 32 * \i]
    vpmaddwd ymm14, ymm14, [rip + k_ones]
    vpaddd  ymm\i, ymm\i, ymm14
    .endif
.endm

// eight blocks into 16 bit sums, then those into 32 bits. eight is how many the sums can take (tools/net.py)
.macro EIGHT mode, n, last, first
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    vpxor   xmm\i, xmm\i, xmm\i
    .endif
    .endr
    .p2align 4
8:
    .irp    half, 0, 1
    .if \n > WIDEST
    PAIRS3  \mode, 128 * \half
    .else
    PAIRS   \mode, 128 * \half
    .endif
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    DOT     \i, 32 * \n * \half
    .endif
    .endr
    .endr
    add     rax, 256
    .ifc \mode,d
    add     rcx, 256
    add     r8, 256
    .endif
    add     r12, 64 * \n
    test    eax, 1023
    jnz     8b
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    vpmaddwd ymm\i, ymm\i, [rip + k_ones]
    .if \first == 0
    vpaddd  ymm\i, ymm\i, [rT + T_SUMS + 32 * \i]
    .endif
    .if \last == 0
    vmovdqa [rT + T_SUMS + 32 * \i], ymm\i
    .endif
    .endif
    .endr
.endm

// from here to the eval there's nothing to do at the same time, so it's all about how long the chain is.
// the lanes of a to d added up: a = the four sums, the same in both halves
.macro FOLD4 a, b, c, d
    vpunpckldq ymm15, \a, \b
    vpunpckhdq \a, \a, \b
    vpunpckldq ymm14, \c, \d
    vpunpckhdq \c, \c, \d
    vpaddd  \a, \a, ymm15
    vpaddd  \c, \c, ymm14
    vpunpcklqdq ymm15, \a, \c
    vpunpckhqdq \a, \a, \c
    vpaddd  \a, \a, ymm15
    vperm2i128 ymm15, \a, \a, 1
    vpaddd  \a, \a, ymm15
.endm
// two, or one. what's behind them doesn't matter, it has no weight
.macro FOLD2 a, b
    vpunpckldq ymm15, \a, \b
    vpunpckhdq \a, \a, \b
    vpaddd  \a, \a, ymm15
    vpshufd ymm15, \a, 0xee
    vpaddd  \a, \a, ymm15
    vperm2i128 ymm15, \a, \a, 1
    vpaddd  \a, \a, ymm15
.endm
.macro FOLD1 a
    vpshufd ymm15, \a, 0xee
    vpaddd  \a, \a, ymm15
    vpshufd ymm15, \a, 0x55
    vpaddd  \a, \a, ymm15
    vperm2i128 ymm15, \a, \a, 1
    vpaddd  \a, \a, ymm15
.endm

// one pair of second layer outputs, spread over ymm15, times its weights for q * 8 third layer outputs
.macro ROWS p, q, src
    .if (\p & 3) == 0
    vpshufd ymm15, \src, 0x00
    .elseif (\p & 3) == 1
    vpshufd ymm15, \src, 0x55
    .elseif (\p & 3) == 2
    vpshufd ymm15, \src, 0xaa
    .else
    vpshufd ymm15, \src, 0xff
    .endif
    .irp    j, 0, 1, 2, 3
    .if \j < \q
    .if \p == 0
    ROW_FIRST \j
    .else
    ROW     \p, \j
    .endif
    .endif
    .endr
.endm
.macro ROW_FIRST j
    .if \j == 0
    vpmaddwd ymm1, ymm15, [r12 + SM_L2W]
    vpaddd  ymm1, ymm1, [r12 + SM_L2B]
    .elseif \j == 1
    vpmaddwd ymm2, ymm15, [r12 + SM_L2W + 32]
    vpaddd  ymm2, ymm2, [r12 + SM_L2B + 32]
    .elseif \j == 2
    vpmaddwd ymm3, ymm15, [r12 + SM_L2W + 64]
    vpaddd  ymm3, ymm3, [r12 + SM_L2B + 64]
    .else
    vpmaddwd ymm4, ymm15, [r12 + SM_L2W + 96]
    vpaddd  ymm4, ymm4, [r12 + SM_L2B + 96]
    .endif
.endm
.macro ROW p, j
    vpmaddwd ymm14, ymm15, [r12 + SM_L2W + 128 * \p + 32 * \j]
    .if \j == 0
    vpaddd  ymm1, ymm1, ymm14
    .elseif \j == 1
    vpaddd  ymm2, ymm2, ymm14
    .elseif \j == 2
    vpaddd  ymm3, ymm3, ymm14
    .else
    vpaddd  ymm4, ymm4, ymm14
    .endif
.endm

// 16 third layer outputs clipped to 0..1 (at 1 << 13), squared, times the last weights
.macro LAST x, at
    vpminuw \x, \x, [rip + k_8192]
    vpaddw  ymm13, \x, \x
    vpsllw  ymm14, \x, 2
    vpmulhuw \x, ymm13, ymm14
    vpmaddwd \x, \x, [r12 + SM_L3W + \at]
.endm

// the n sums in ymm0 on to the eval in eax. r12 the bucket's small layers
.macro SMALL_LAYERS n, q
    // second layer: sums plus biases, clipped to 0..1 (at 1 << 14) and squared. packing unsigned clips below zero
    FOLD4   ymm0, ymm1, ymm2, ymm3
    vpaddd  ymm0, ymm0, [r12 + SM_L1B]
    .if \n == 5
    FOLD1   ymm4
    .elseif \n == 7
    FOLD4   ymm4, ymm5, ymm6, ymm12
    .elseif \n >= 8
    FOLD4   ymm4, ymm5, ymm6, ymm7
    .else
    .error "no way to fold this many"
    .endif
    vpaddd  ymm4, ymm4, [r12 + SM_L1B + 32]
    vpackusdw ymm0, ymm0, ymm4
    vpminuw ymm0, ymm0, [rip + k_16384]
    vpaddw  ymm0, ymm0, ymm0
    vpmulhuw ymm0, ymm0, ymm0
    .if \n > 8
    .if \n == 10
    FOLD2   ymm8, ymm9
    vpaddd  ymm8, ymm8, [r12 + SM_L1B + 64]
    vpackusdw ymm8, ymm8, ymm8
    .elseif \n == 13
    FOLD4   ymm8, ymm9, ymm10, ymm11
    FOLD1   ymm12
    vpaddd  ymm8, ymm8, [r12 + SM_L1B + 64]
    vpaddd  ymm12, ymm12, [r12 + SM_L1B + 96]
    vpackusdw ymm8, ymm8, ymm12
    .else
    .error "no way to fold this many"
    .endif
    vpminuw ymm8, ymm8, [rip + k_16384]
    vpaddw  ymm8, ymm8, ymm8
    vpmulhuw ymm8, ymm8, ymm8
    .endif

    // third layer, two inputs at a time
    ROWS    0, \q, ymm0
    ROWS    1, \q, ymm0
    ROWS    2, \q, ymm0
    .if \n > 6
    ROWS    3, \q, ymm0
    .endif
    .if \n > 8
    ROWS    4, \q, ymm8
    .endif
    .if \n > 10
    ROWS    5, \q, ymm8
    ROWS    6, \q, ymm8
    .endif

    // last layer
    vpsrad  ymm1, ymm1, 12
    vpsrad  ymm2, ymm2, 12
    vpsrad  ymm3, ymm3, 12
    vpackusdw ymm1, ymm1, ymm2
    .if \q > 3
    vpsrad  ymm4, ymm4, 12
    .endif
    vpackusdw ymm3, ymm3, ymm4      // no fourth, no weights for it
    LAST    ymm1, 0
    LAST    ymm3, 32
    vpaddd  ymm1, ymm1, ymm3
    vperm2i128 ymm2, ymm1, ymm1, 1
    vpaddd  xmm1, xmm1, xmm2
    vpshufd xmm2, xmm1, 0x4e
    vpaddd  xmm1, xmm1, xmm2
    vpshufd xmm2, xmm1, 0xb1
    vpaddd  xmm1, xmm1, xmm2
    vmovd   eax, xmm1
    add     eax, [r12 + SM_L3B]
    // times 400 over 1 << 24 is times 25 over 1 << 20. toward zero
    cdqe
    mov     ecx, eax
    lea     rax, [rax + rax * 4]
    sar     ecx, 31
    lea     rax, [rax + rax * 4]
    shr     ecx, 12
    add     rax, rcx
    sar     rax, 20
    ret
.endm

// the same kernel with every loop body there once, for the sake of the instruction cache. a half without a column
// (rcx for the first, r13 for the second is 0) is one that's already up to date.
// pointers stand 128 bytes in, so that all offsets fit a byte
.macro BLOCKS mode, n
    .irp    half, 0, 1
    .if \n > WIDEST
    PAIRS3  \mode, 128 * \half - 128
    .else
    PAIRS   \mode, 128 * \half - 128
    .endif
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    DOT     \i, 32 * \n * \half - 128
    .endif
    .endr
    .endr
    add     rax, 256
    .ifnc \mode,p
    add     rcx, 256
    add     r8, 256
    .ifnc \mode,d
    add     rdx, 256
    .ifc \mode,c
    add     rsi, 256
    .endif
    .endif
    .endif
    add     r12, 64 * \n
    .if KIND == 0
    test    eax, 0x300
    .else
    test    eax, 0x700
    .endif
.endm
.macro EVAL_FOLDED set, b, n, q
    .p2align 6
    .globl  eval\b\()_\set
eval\b\()_\set:
    mov     r12, [r12]
    sub     rax, -128
    vpxor   xmm12, xmm12, xmm12
    sub     r8, -128
    sub     r12, -128
    xor     r13d, r13d
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    .if KIND == 0
    vmovdqa [rT + T_SUMS + 32 * \i], ymm12
    .else
    vpxor   xmm\i, xmm\i, xmm\i
    .endif
    .endif
    .endr
24: // a half: weights to add in rcx, 0 when its values are there already, to take off in rdx and maybe rsi
    test    rcx, rcx
    jz      26f
    sub     rcx, -128
    sub     rdx, -128
    test    rsi, rsi
    jz      26f
    sub     rsi, -128
26: .if KIND == 0
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    vpxor   xmm\i, xmm\i, xmm\i
    .endif
    .endr
    .endif
    test    rcx, rcx
    jz      20f
    test    rsi, rsi
    jnz     15f
    .p2align 4
10: BLOCKS  q, \n
    jnz     10b
    jmp     25f
    .p2align 4
15: BLOCKS  c, \n
    jnz     15b
    jmp     25f
    .p2align 4
20: BLOCKS  p, \n
    jnz     20b
25: .if KIND == 0
    // into 32 bits
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    vpmaddwd ymm\i, ymm\i, [rip + k_ones]
    vpaddd  ymm\i, ymm\i, [rT + T_SUMS + 32 * \i]
    vmovdqa [rT + T_SUMS + 32 * \i], ymm\i
    .endif
    .endr
    test    eax, 0x700
    jnz     26b
    .endif
    test    r13d, r13d
    jnz     30f
    add     rax, r14                // the other half
    add     r8, r14
    mov     rcx, [rT + T_HALF]
    mov     rdx, [rT + T_HALF + 8]
    mov     rsi, [rT + T_HALF + 16]
    not     r13d
    jmp     24b
30: sub     r12, 32 * 32 * \n + 128
    mov     rdx, [rT + T_HALF + 24]
    mov     rsi, [rT + T_HALF + 32]
    SMALL_LAYERS \n, \q
.endm

// n live second layer outputs, q groups of 8 third layer outputs. mus and mth say how each half comes
.macro EVAL_KERNEL b, n, q, mus, mth
    .p2align 6
    .globl  eval\b\()_\mus\mth
eval\b\()_\mus\mth:
    mov     r12, [r12]              // the bucket's small layers (gen/small.bin)
    .if \n <= 10
    vpxor   xmm12, xmm12, xmm12
    .endif
    EIGHT   \mus, \n, 0, 1
    EIGHT   \mus, \n, 0, 0
    add     rax, r14
    .ifc \mus,d
    add     r8, r14
    .endif
    .ifc \mth,d
    mov     rcx, r13
    .endif
    EIGHT   \mth, \n, 0, 0
    EIGHT   \mth, \n, 1, 0
    sub     r12, 32 * 32 * \n

    SMALL_LAYERS \n, \q
.endm
