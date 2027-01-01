#include "defs.inc"
#include "nnue_kernels.inc"
#include "nnue_512.inc"

    .text
// the same eight kernels for every way to add up the second layer (KIND), main.S picks a set at the start
.macro KERNELS kernel, set
    \kernel \set, 0, 13, 4
    \kernel \set, 1, 10, 4
    \kernel \set, 2, 7, 3
    \kernel \set, 3, 7, 3
    \kernel \set, 4, 7, 3
    \kernel \set, 5, 7, 4
    \kernel \set, 6, 5, 3
    \kernel \set, 7, 5, 3
.endm
.set KIND, 0
    KERNELS EVAL_FOLDED, f
#ifdef CHECK_KINDS
.set KIND, 3
    KERNELS EVAL_FOLDED, v
    KERNELS EVAL_FOLDED, e
#else
.set KIND, 1
    KERNELS EVAL_FOLDED, v
.set KIND, 2
    KERNELS EVAL_FOLDED, e
#endif
    KERNELS EVAL_512, z

// which kernel runs for how many pieces, and with which small layers
#ifdef __APPLE__
    .section __DATA,__const
#elif defined(_WIN32)
    .data
#else
    .section .data.rel.ro,"aw",@progbits
#endif
    .p2align 6
.macro KERNEL_SET layers, set, b
    .quad   \layers + 16384 * \b
    .quad   eval\b\()_\set, 0, 0, 0
    .quad   0, 0, 0
.endm
    // 8 kernels by piece count: bare kings use the first, all 32 the last
.macro TABLE layers, set
.set COUNT, 0
.rept 33
    .if COUNT < 6
    KERNEL_SET \layers, \set, 0
    .elseif COUNT < 10
    KERNEL_SET \layers, \set, 1
    .elseif COUNT < 14
    KERNEL_SET \layers, \set, 2
    .elseif COUNT < 17
    KERNEL_SET \layers, \set, 3
    .elseif COUNT < 21
    KERNEL_SET \layers, \set, 4
    .elseif COUNT < 25
    KERNEL_SET \layers, \set, 5
    .elseif COUNT < 29
    KERNEL_SET \layers, \set, 6
    .else
    KERNEL_SET \layers, \set, 7
    .endif
.set COUNT, COUNT + 1
.endr
.endm
    .globl  C(net_table), C(net_table_v), C(net_table_e), C(net_table_z)
C(net_table):
    TABLE   C(net_small), f
C(net_table_v):
    TABLE   C(net_small), v
C(net_table_e):
    TABLE   C(net_small), e
C(net_table_z):
    TABLE   C(net_small_z), z
