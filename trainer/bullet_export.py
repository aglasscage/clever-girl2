#!/usr/bin/env python3
# turns a bullet checkpoint (trainer/bullet, float weights) into the net file the engine reads
#
#   python3 trainer/bullet_export.py build/bullet/net-40 nets/net.bin
#
# the float parts are saved next to it as .npy, --from-npy writes a net from those again

import argparse

import numpy as np

# the same numbers as src/nnue.cpp and trainer/bullet/src/main.rs
net_marker = 0x44454538
king_buckets = 16
output_buckets = 8
l2_size = 16
l3_size = 32

# first layer weights are scaled by qa. after it every scale is a power of 2: pairs come out at
# 255 * 255 / 512 and the second layer's 8 bit weights are scaled so its sums come out at 1 << 14,
# which keeps them within 127 / that = 0.984 (cg-train clips them there). the third layer's squared
# inputs are at 1 << 14 and its weights at 2048, the fourth's at 1 << 13 and 2048
qa = 255
s1 = 1 << 14
q_l1 = s1 / (255 * 255 / 512)
s2 = 1 << 14
s3 = 1 << 13
q = 2048


def pair_order(l1):
    """an order for the first layer's pairs where the avx2 loop's 16 bit sums can't overflow. it adds 256
    pairs up in 16 lanes, 16 to a lane, so swap pairs between lanes until no output's lane is too heavy"""
    half = l1.shape[2] // 2
    limit = 32767 // 127
    # weight of each sign per pair, for every bucket, side and output
    w = np.concatenate([l1[:, :, :half], l1[:, :, half:]], axis=1).reshape(-1, half).T.astype(np.int64)
    cost = np.concatenate([np.maximum(w, 0), np.maximum(-w, 0)], axis=1)

    def over(sums):
        return (np.maximum(sums - limit, 0) ** 2).sum(-1)

    rng = np.random.default_rng(1)
    count = half // 16
    lanes = rng.permutation(half).reshape(count, 16)
    total = cost[lanes].sum(1)
    bad = over(total)
    for _ in range(1000000):
        if not bad.any():
            break
        i = int(bad.argmax()) if rng.random() < 0.7 else int(rng.integers(count))
        j, x = int(rng.integers(count)), int(rng.integers(16))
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
    assert not bad.any(), "no order found that fits 16 bit sums"

    # a lane gets two neighbors from each of 8 blocks of 32, in the order avx2 packs them
    packed = np.concatenate([np.arange(0, 8), np.arange(16, 24), np.arange(8, 16), np.arange(24, 32)])
    order = np.zeros((half // 32, 32), int)
    for lane in range(count):
        part, k = divmod(lane, 16)
        order[8 * part:8 * part + 8, packed[2 * k:2 * k + 2]] = lanes[lane].reshape(8, 2)
    order = order.flatten()
    return np.concatenate([order, order + half])


def write_net(parts, path):
    ft_w, ft_b, l1_w, l1_b, l2_w, l2_b, l3_w, l3_b = parts
    h = len(ft_b)
    l1 = np.round(l1_w * q_l1)
    clipped = np.mean(np.abs(l1) > 127)
    if clipped > 0:
        print(f"{clipped:.4%} of the second layer's weights clipped to 8 bits")
    l1 = np.clip(l1, -127, 127).reshape(-1, l2_size, h)
    order = pair_order(l1)
    with open(path, "wb") as f:
        f.write(np.int32(net_marker).tobytes())
        f.write(np.round(ft_w * qa).astype(np.int16).reshape(-1, h)[:, order].tobytes())
        f.write(np.round(ft_b * qa).astype(np.int16)[order].tobytes())
        # the transposed save is [bucket][output][input] for all three. the engine wants the second
        # as [bucket][group of 4 inputs][output][input in the group]
        l1 = l1[:, :, order].reshape(-1, l2_size, h // 4, 4).transpose(0, 2, 1, 3)
        f.write(np.ascontiguousarray(l1).astype(np.int8).tobytes())
        f.write(np.round(l1_b * s1).astype(np.int32).tobytes())
        # the third by pairs of inputs, each output's two weights side by side
        l2 = np.round(l2_w * q).reshape(-1, l3_size, l2_size // 2, 2).transpose(0, 2, 1, 3)
        f.write(np.ascontiguousarray(l2).astype(np.int16).tobytes())
        f.write(np.round(l2_b * s2 * q).astype(np.int32).tobytes())
        f.write(np.round(l3_w * q).astype(np.int32).tobytes())
        f.write(np.round(l3_b * s3 * q).astype(np.int32).tobytes())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("checkpoint", help="a checkpoint directory, with quantised.bin in it")
    parser.add_argument("out")
    parser.add_argument("--hidden", type=int, default=1024)
    parser.add_argument("--from-npy", help="the float parts saved by an earlier export, in place of the checkpoint")
    args = parser.parse_args()

    if args.from_npy:
        parts = [p.astype(np.float32) for p in np.load(args.from_npy, allow_pickle=True)]
    else:
        # the shared weights are already added into every king bucket by the bullet save format
        h = args.hidden
        b = output_buckets
        sizes = [768 * king_buckets * h, h, b * l2_size * h, b * l2_size, b * l3_size * l2_size, b * l3_size, b * l3_size, b]
        floats = np.fromfile(f"{args.checkpoint}/quantised.bin", dtype="<f4")
        assert len(floats) >= sum(sizes), "checkpoint is smaller than this net"
        parts = np.split(floats[:sum(sizes)], np.cumsum(sizes)[:-1])
        np.save(args.out.rsplit(".", 1)[0] + ".npy", np.array(parts, dtype=object), allow_pickle=True)
    write_net(parts, args.out)
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
