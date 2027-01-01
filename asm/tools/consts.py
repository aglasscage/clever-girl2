#!/usr/bin/env python3
"""consts.py <out>: every constant table of the engine, laid out as defs.inc says (K_...)."""
import math
import os
import re
import struct
import sys

M64 = (1 << 64) - 1
SIZE = 180224
out = bytearray(SIZE)


def put(at, fmt, values):
    data = struct.pack('<%d%s' % (len(values), fmt), *values)
    out[at:at + len(data)] = data


# hash keys: 12 pieces by square, 16 castling rights, 8 ep files, side to move
state = 0x7a3c9e15d2b84f61
def rnd():
    global state
    state ^= state >> 12
    state ^= (state << 25) & M64
    state ^= state >> 27
    return state * 0x2545f4914f6cdd1d & M64


zob = [[rnd() for _ in range(64)] for _ in range(12)]
put(0, 'Q', [k for row in zob for k in row])
put(6656, 'Q', [rnd() for _ in range(16)])
put(6784, 'Q', [rnd() for _ in range(8)])
side = rnd()
put(6848, 'Q', [side])

# piece counts: all in byte 0, pawns in 1 and 2, other pieces but the king in 3 and 4
put(6912, 'Q', [0x101] + [0x1000001] * 4 + [1, 0x10001] + [0x100000001] * 4 + [1, 0])

# late move limits: 4 + depth squared * 70 / 64, 52% of it when not improving. none past depth 6
limits = [4 + d * d * 70 // 64 for d in range(7)]
put(7040, 'B', [x * 52 // 100 for x in limits] + [0] + limits + [0])

lost = {4: 3, 7: 1, 0: 2, 60: 12, 63: 4, 56: 8}     # e1 h1 a1 e8 h8 a8
put(7104, 'B', [15 & ~lost.get(s, 0) for s in range(64)])

# view codes: which weights a view uses with its king here (bits 20 up) and how squares turn (the same flip
# twice, for from and to)
layout = [0, 1, 2, 3, 4, 5, 6, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 12, 12, 13, 13, 14, 14, 15, 15, 14, 14, 15, 15]
codes = []
for view in range(2):
    for s in range(64):
        flip = 56 * view
        if (s ^ flip) & 4:
            flip ^= 7
        q = s ^ flip
        codes.append(flip * 65 | layout[(q >> 3) * 4 + (q & 3)] << 20)
put(7168, 'I', codes)
put(7680, 'I', [100, 300, 300, 500, 900, 0, 100, 300, 300, 500, 900, 0, 0, 0, 0, 0])
put(7872, 'I', [100, 300, 300, 500, 900] + [0] * 11)

# squares that touch a castling right we have. K: e1 h1, Q: e1 a1, k: e8 h8, q: e8 a8
put(7744, 'Q', [(0x90 if r & 1 else 0) | (0x11 if r & 2 else 0) | (0x90 << 56 if r & 4 else 0) | (0x11 << 56 if r & 8 else 0)
                for r in range(16)])


def step(s, dx, dy):
    x, y = s % 8 + dx, s // 8 + dy
    return x + 8 * y if 0 <= x < 8 and 0 <= y < 8 else -1


def ray(s, dx, dy):
    r = []
    while (s := step(s, dx, dy)) >= 0:
        r.append(s)
    return r


def bb(squares):
    return sum(1 << s for s in squares)


axes = [(1, 1), (-1, 1), (1, 0), (0, 1)]            # diagonal, antidiagonal, rank, file
put(8192, 'Q', [bb(ray(s, x, y) + ray(s, -x, -y)) for s in range(64) for x, y in axes])
hops = [
    [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)],
    [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)],
    [(-1, 1), (1, 1)],
    [(-1, -1), (1, -1)],
]
leap = [[[t for x, y in h if (t := step(s, x, y)) >= 0] for s in range(64)] for h in hops]
put(10240, 'Q', [bb(t) for h in leap for t in h])

# late move reductions in 1024ths of a ply: 0.35 + log(depth) * log(move) / 2.53
put(12288, 'h', [int((0.35 + math.log(d) * math.log(m) / 2.53) * 1024.0) if d and m else 0
                 for d in range(64) for m in range(64)])

between = [0] * 4096
line = [0] * 4096
for s in range(64):
    for x, y in axes + [(-x, -y) for x, y in axes]:
        r = ray(s, x, y)
        for i, t in enumerate(r):
            between[s * 64 + t] = bb(r[:i])
            line[s * 64 + t] = bb(r + ray(s, -x, -y) + [s])
put(20480, 'Q', between)
put(53248, 'Q', line)

# every reversible move by the key change it makes, in a cuckoo table: each has two slots it can be in
keys, moves, bloom = [0] * 8192, [0] * 8192, bytearray(8192)
for p in range(12):
    kind = p % 6
    for s in range(64):
        if kind == 0:
            continue
        if kind in (1, 5):
            to = leap[0 if kind == 1 else 1][s]
        else:
            use = {2: axes[:2], 3: axes[2:], 4: axes}[kind]
            to = [t for x, y in use for t in ray(s, x, y) + ray(s, -x, -y)]
        for t in sorted(to):
            if t < s:
                continue
            k, m = zob[p][s] ^ zob[p][t] ^ side, s | t << 8
            bloom[k >> 35 & 8191] |= 1 << (k >> 32 & 7)
            at = k & 8191
            while True:
                keys[at], k = k, keys[at]
                moves[at], m = m, moves[at]
                if not k:
                    break
                at = (k >> 16 & 8191) if at == k & 8191 else k & 8191
put(86016, 'B', bloom)
put(94208, 'Q', keys)
put(159744, 'H', moves)

# slider masks and multipliers. where each square's attacks are goes in at startup
magics = re.findall(r'0x[0-9a-f]+', open(os.path.join(os.path.dirname(__file__), '../magics.inc')).read())
put(176128, 'Q', [v for i in range(128) for v in (int(magics[2 * i], 16), int(magics[2 * i + 1], 16), 0, 0)])

open(sys.argv[1], 'wb').write(out)
