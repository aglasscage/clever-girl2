#!/usr/bin/env python3
"""Turns nets/default.bin into the layout the avx2 kernels read. Same net, same evals.

First layer: every column is cut into 16 blocks of 32 pairs, a block's 32 'a' values next to its 32 'b' values.
Second layer: outputs whose weights and bias are all zero can never be anything but zero, so only the live ones
are kept (13, 10, 7, 7, 7, 7, 5, 5 of 16 by material bucket).

The kernels add products up in 16 bits and only widen every 8 blocks. That's exact as long as no 16 bit lane can
get past 32767, and which pairs share a lane is up to us: a pair may stand anywhere, the first layer just has to
be stored in the same order. So the pairs are dealt out until every lane of every output of every bucket is safe
even if all its inputs are at their largest (checked below, not assumed).
"""
import sys
import numpy as np

HIDDEN = 1024
HALF = HIDDEN // 2
TOP = 127                   # largest pair
LIMIT = 32767 // TOP        # so this much weight of one sign fits a lane


def load(path):
    raw = open(path, 'rb').read()
    assert int.from_bytes(raw[:4], 'little') == 0x44454538
    at = 4

    def take(dtype, *shape):
        nonlocal at
        n = int(np.prod(shape)) * np.dtype(dtype).itemsize
        a = np.frombuffer(raw, dtype=dtype, count=int(np.prod(shape)), offset=at).reshape(shape)
        at += n
        return a

    net = {
        'ft': take('<i2', 16, 768, HIDDEN),
        'ftb': take('<i2', HIDDEN),
        'l1': take('i1', 8, HIDDEN // 4, 16, 4),
        'l1b': take('<i4', 8, 16),
        'l2': take('<i2', 8, 8, 32, 2),
        'l2b': take('<i4', 8, 32),
        'l3': take('<i4', 8, 32),
        'l3b': take('<i4', 8),
    }
    assert at == len(raw)
    return net


def live(net, b):
    """live second layer outputs and live third layer outputs of bucket b"""
    w = net['l1'][b].transpose(0, 2, 1).reshape(HIDDEN, 16).astype(np.int64)
    up = net['l1b'][b].astype(np.int64) + TOP * np.maximum(w, 0).sum(0)
    outs = [j for j in range(16) if up[j] > 0]
    l2 = net['l2'][b].transpose(0, 2, 1).reshape(16, 32).astype(np.int64)
    hi = net['l2b'][b].astype(np.int64) + (np.maximum(l2[outs], 0) * 16384).sum(0)
    tops = [k for k in range(32) if net['l3'][b][k] != 0 and hi[k] > 0]
    return outs, tops


def deal(net):
    """32 lanes of 16 pairs, no lane of any output heavier than LIMIT in either direction"""
    cols = []
    for b in range(8):
        w = net['l1'][b].transpose(0, 2, 1).reshape(HIDDEN, 16).astype(np.int64)[:, live(net, b)[0]]
        for half in (w[:HALF], w[HALF:]):
            cols += [np.maximum(half, 0), np.maximum(-half, 0)]
    cost = np.concatenate(cols, axis=1)
    r = np.random.default_rng(1)
    lanes = r.permutation(HALF).reshape(32, 16)
    total = cost[lanes].sum(1)
    over = lambda s: (np.maximum(s - LIMIT, 0) ** 2).sum(-1)
    bad = over(total)
    while bad.sum():
        i = int(bad.argmax()) if r.random() < 0.7 else int(r.integers(32))
        j, x = int(r.integers(32)), int(r.integers(16))
        if i == j:
            continue
        gain = cost[lanes[j]] - cost[lanes[i, x]]
        a, b = over(total[i] + gain), over(total[j] - gain)
        y = int((a + b).argmin())
        if a[y] + b[y] <= bad[i] + bad[j]:
            lanes[i, x], lanes[j, y] = lanes[j, y], lanes[i, x]
            total[i] += gain[y]
            total[j] -= gain[y]
            bad[i], bad[j] = a[y], b[y]
    assert total.max() <= LIMIT and sorted(lanes.flatten()) == list(range(HALF))
    return lanes


def main():
    net = load(sys.argv[1])
    lanes = deal(net)
    # the kernel's packing leaves a block's pairs in this order: 0-7, 16-23, 8-15, 24-31
    packed = np.concatenate([np.arange(0, 8), np.arange(16, 24), np.arange(8, 16), np.arange(24, 32)])
    # stream[block, byte after packing] = pair. bytes 2 l and 2 l + 1 go to lane l
    stream = np.zeros((16, 32), int)
    for half in range(2):
        for l in range(16):
            stream[8 * half:8 * half + 8, 2 * l:2 * l + 2] = lanes[16 * half + l].reshape(8, 2)
    # where the first layer has to put them for that
    place = np.zeros((16, 32), int)
    place[:, packed] = stream
    order = np.concatenate([np.concatenate([p, p + HALF]) for p in place])
    assert sorted(order) == list(range(HIDDEN))

    ft = open(sys.argv[2], 'wb')
    ft.write(net['ft'][:, :, order].astype('<i2').tobytes())
    ft.write(net['ftb'][order].astype('<i2').tobytes())
    ft.close()

    # per bucket, 16 KB apart: second layer weights at 0, block by block, 32 for the first live output, 32 for the
    # next, ... the side to move's half, then the other. at 13312 its biases (four x i32 twice, 4 times), the third layer's biases
    # (32 x i32), the last layer's weights (32 x i16, in the order packing leaves its inputs) and bias (i32 in 64
    # bytes), then the third layer's weights: two inputs side by side for each of 32 outputs
    small = open(sys.argv[3], 'wb')
    small_z = open(sys.argv[4], 'wb')
    for b in range(8):
        outs, tops = live(net, b)
        w = net['l1'][b].transpose(0, 2, 1).reshape(HIDDEN, 16)[:, outs]
        n = len(outs)
        both = np.concatenate([stream, stream + HALF])
        blocks = w[both].transpose(0, 2, 1)                                     # block, output, 32 pairs
        wide = blocks.astype(np.int64)
        for eight in range(4):                                                  # the promise the kernels rely on
            part = wide[8 * eight:8 * eight + 8].transpose(1, 0, 2).reshape(n, 8, 16, 2)
            assert np.maximum(part, 0).sum((1, 3)).max() * TOP <= 32767
            assert np.maximum(-part, 0).sum((1, 3)).max() * TOP <= 32768
            assert abs(part).sum(3).max() * TOP <= 32767
        part = blocks.astype('i1').tobytes()
        part += bytes(13312 - len(part))
        # the 512 bit kernels take two blocks at once and pack them into 8 byte pieces in this order
        two = blocks.astype('i1').reshape(16, 2, n, 4, 8)
        wide_z = np.stack([two[:, k & 1, :, [0, 2, 1, 3][k >> 1]] for k in range(8)], axis=2)
        part_z = np.ascontiguousarray(wide_z).tobytes()
        part_z += bytes(13312 - len(part_z))
        pad = lambda a, size: np.concatenate([a, np.zeros(size - len(a), a.dtype)])
        four = pad(net['l1b'][b][outs], 16).reshape(4, 1, 4)
        part += np.concatenate([four, four], axis=1).astype('<i4').tobytes()
        part += pad(net['l2b'][b][tops], 32).astype('<i4').tobytes()
        l3 = pad(net['l3'][b][tops], 32)
        after = [0, 1, 2, 3, 8, 9, 10, 11, 4, 5, 6, 7, 12, 13, 14, 15]
        part += np.concatenate([l3[:16][after], l3[16:][after]]).astype('<i2').tobytes()
        part += int(net['l3b'][b]).to_bytes(4, 'little', signed=True) + bytes(60)
        l2 = net['l2'][b].transpose(0, 2, 1).reshape(16, 32)[outs][:, tops]     # input, output
        full = np.zeros((16, 32), '<i2')
        full[:n, :len(tops)] = l2
        part += full.reshape(8, 2, 32).transpose(0, 2, 1).tobytes()
        part += bytes(16384 - len(part))
        small.write(part)
        small_z.write(part_z + part[13312:])
        print(b, 'live', n, 'then', len(tops), file=sys.stderr)
    small.close()
    small_z.close()


if __name__ == '__main__':
    main()
