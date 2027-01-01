// The same kernels 512 bits at a time, for cpus with avx512-vnni: 64 pairs a step, sums straight into 32 bits. The second
// layer's weights stand in another order for it (net_small_z). With EMU512 every step is built from two 256 bit ones,
// registers in memory, to check this on a cpu that hasn't got them.

#ifdef EMU512
    .bss
    .p2align 6
emu:    .skip 64 * 32
    .text
.macro Z_LOAD d, base, off
    vmovdqa ymm14, [\base + \off]
    vmovdqa ymm15, [\base + \off + 32]
    vmovdqa [rip + emu + 64 * \d], ymm14
    vmovdqa [rip + emu + 64 * \d + 32], ymm15
.endm
.macro Z_STORE base, off, s
    vmovdqa ymm14, [rip + emu + 64 * \s]
    vmovdqa ymm15, [rip + emu + 64 * \s + 32]
    vmovdqa [\base + \off], ymm14
    vmovdqa [\base + \off + 32], ymm15
.endm
.macro Z_OP op, d, a, b
    vmovdqa ymm14, [rip + emu + 64 * \a]
    vmovdqa ymm15, [rip + emu + 64 * \a + 32]
    \op     ymm14, ymm14, [rip + emu + 64 * \b]
    \op     ymm15, ymm15, [rip + emu + 64 * \b + 32]
    vmovdqa [rip + emu + 64 * \d], ymm14
    vmovdqa [rip + emu + 64 * \d + 32], ymm15
.endm
.macro Z_OPM op, d, base, off
    vmovdqa ymm14, [rip + emu + 64 * \d]
    vmovdqa ymm15, [rip + emu + 64 * \d + 32]
    \op     ymm14, ymm14, [\base + \off]
    \op     ymm15, ymm15, [\base + \off + 32]
    vmovdqa [rip + emu + 64 * \d], ymm14
    vmovdqa [rip + emu + 64 * \d + 32], ymm15
.endm
.macro Z_DOT d, a, base, off
    .irp    h, 0, 32
    vmovdqa ymm14, [rip + emu + 64 * \a + \h]
    vpmaddubsw ymm14, ymm14, [\base + \off + \h]
    vpmaddwd ymm14, ymm14, [rip + k_ones]
    vpaddd  ymm14, ymm14, [rip + emu + 64 * \d + \h]
    vmovdqa [rip + emu + 64 * \d + \h], ymm14
    .endr
.endm
.macro Z_ZERO d
    vpxor   xmm14, xmm14, xmm14
    vmovdqa [rip + emu + 64 * \d], ymm14
    vmovdqa [rip + emu + 64 * \d + 32], ymm14
.endm
.macro Z_HALVE d
    vmovdqa ymm\d, [rip + emu + 64 * \d]
    vpaddd  ymm\d, ymm\d, [rip + emu + 64 * \d + 32]
.endm
#else
.macro Z_LOAD d, base, off
    vmovdqa64 zmm\d, [\base + \off]
.endm
.macro Z_STORE base, off, s
    vmovdqa64 [\base + \off], zmm\s
.endm
.macro Z_OP op, d, a, b
    \op     zmm\d, zmm\a, zmm\b
.endm
.macro Z_OPM op, d, base, off
    \op     zmm\d, zmm\d, [\base + \off]
.endm
.macro Z_DOT d, a, base, off
    vpdpbusd zmm\d, zmm\a, [\base + \off]
.endm
.macro Z_ZERO d
    vpxord  xmm\d, xmm\d, xmm\d
.endm
.macro Z_HALVE d                // both halves of zmm d added up in ymm d
    vextracti64x4 ymm31, zmm\d, 1
    vpaddd  ymm\d, ymm\d, ymm31
.endm
#endif

// 64 pairs. sums in 0 to 12, zero in 24, the rest is what it works with
.macro UPDATE_512 mode, d, off
    Z_OPM   vpaddw, \d, rcx, \off
    Z_OPM   vpsubw, \d, rdx, \off
    .ifc \mode,c
    Z_OPM   vpsubw, \d, rsi, \off
    .endif
    Z_STORE r8, \off, \d
.endm
.macro BLOCK_512 mode, n
    Z_LOAD  16, rax, 0              // a of the first 32 pairs, their b, a of the other 32, their b
    Z_LOAD  17, rax, 64
    Z_LOAD  18, rax, 128
    Z_LOAD  19, rax, 192
    .ifnc \mode,p
    UPDATE_512 \mode, 16, 0
    UPDATE_512 \mode, 17, 64
    UPDATE_512 \mode, 18, 128
    UPDATE_512 \mode, 19, 192
    .endif
    Z_OP    vpackuswb, 16, 16, 18
    Z_OP    vpackuswb, 17, 17, 19
    Z_OP    vpunpcklbw, 20, 24, 16
    Z_OP    vpunpckhbw, 21, 24, 16
    Z_OP    vpunpcklbw, 22, 17, 24
    Z_OP    vpunpckhbw, 23, 17, 24
    Z_OP    vpmulhuw, 20, 20, 22
    Z_OP    vpmulhuw, 21, 21, 23
    Z_OP    vpackuswb, 20, 20, 21
    Z_OP    vpavgb, 20, 20, 24
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    Z_DOT   \i, 20, r12, 64 * \i
    .endif
    .endr
    add     rax, 256
    .ifnc \mode,p
    add     rcx, 256
    add     rdx, 256
    .ifc \mode,c
    add     rsi, 256
    .endif
    add     r8, 256
    .endif
    add     r12, 64 * \n
    test    eax, 0x700
.endm

// as EVAL_FOLDED
.macro EVAL_512 set, b, n, q
    .p2align 6
    .globl  eval\b\()_\set
eval\b\()_\set:
    mov     r12, [r12]
    xor     r13d, r13d
    Z_ZERO  24
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    Z_ZERO  \i
    .endif
    .endr
24: test    rcx, rcx
    jz      20f
    test    rsi, rsi
    jnz     15f
    .p2align 4
10: BLOCK_512 q, \n
    jnz     10b
    jmp     25f
    .p2align 4
15: BLOCK_512 c, \n
    jnz     15b
    jmp     25f
    .p2align 4
20: BLOCK_512 p, \n
    jnz     20b
25: test    r13d, r13d
    jnz     30f
    add     rax, r14                // the other half
    add     r8, r14
    mov     rcx, [rT + T_HALF]
    mov     rdx, [rT + T_HALF + 8]
    mov     rsi, [rT + T_HALF + 16]
    not     r13d
    jmp     24b
30: sub     r12, 32 * 32 * \n
    mov     rdx, [rT + T_HALF + 24]
    mov     rsi, [rT + T_HALF + 32]
    .irp    i, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
    .if \i < \n
    Z_HALVE \i
    .endif
    .endr
    .if \n <= 12
    vpxor   xmm12, xmm12, xmm12
    .endif
    SMALL_LAYERS \n, \q
.endm
