// The net, as tools/net.py lays it out.

#include "defs.inc"

    RODATA
    .p2align 12
    .globl  C(net_ft), C(net_biases)
C(net_ft):
    .incbin "gen/ft.bin", 0, 25165824
C(net_biases):
    .incbin "gen/ft.bin", 25165824
    .p2align 12
    .globl  C(net_small)
C(net_small):
    .incbin "gen/small.bin"
    .p2align 12
    .globl  C(net_small_z)          // for the 512 bit kernels
C(net_small_z):
    .incbin "gen/small_z.bin"
