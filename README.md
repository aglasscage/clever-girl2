<p align="center"><img src="assets/logo.svg" width="220" alt="Clever Girl 2"></p>

# Clever Girl 2

A UCI chess engine written in C++20 and x86-64 assembly.

## Training rules

1. No direct distillation: every training score comes from Clever Girl's own search.
2. No indirect distillation: every training position comes from Clever Girl's own games.

<sub><i>Clever Girl generated and labelled ~24 billion positions across 11 generations of self-play. The current net was trained on ~13 billion of them.</i></sub>

## Versions

| Version | Elo | Notes |
| --- | --- | --- |
| 2.0 | ~3615 | First release |
| 2.1 | ~3618 | Search tuned again, four small search rules, net also trained on positions from inside the search |
| 2.2 | ~3630 | Much faster search, shared history between threads |

<sub><i>Elo is our own estimate on the CCRL 40/15 4-CPU scale, not an official rating.</i></sub>

## Downloads

| Windows | Linux |
| --- | --- |
| `clever-girl-2.2-windows.exe` | `clever-girl-2.2-linux` |

Needs avx2 (Intel Haswell or newer, AMD Zen or newer). It uses avx-vnni or avx-512 by itself when the cpu has it
and it's faster. To check a download, run it with `bench`. It should print `2077927 nodes`.

<sub>Only use the two `slow-over-64-threads` files if you need more than 64 threads. Future releases will probably
drop them.</sub>

## Build

```
make -C asm                           # x86-64 assembly, the fastest one, asm/obj/clever-girl2
make                                  # C++, build/clever-girl2, for this machine
make ARCH=x86-64-v3                   # C++, runs on any x86 cpu with avx2
make ARCH="x86-64-v4 -mavx512vnni"    # C++, avx-512 with vnni
make debug                            # C++ with sanitizers, build/clever-girl2-debug
```

Needs clang (with lld on linux) and xxd, the assembly also python3 with numpy. The net is built into the
binary. On x86 use a build with at least avx2: without it the net runs on plain scalar code and the engine is
several times slower.

## UCI options

- `Hash` (MB, default 256; a size the machine can't give is halved until it fits)
- `Threads` (default 1, up to 64 in the assembly and 256 in the C++)
- `Move Overhead` (ms kept back from the clock, default 10)
- `SyzygyPath` (folders of Syzygy tablebases, split by `:`, or `;` on windows)

## Inside

**Board**

- Bitboards with magic move generation

**Search**

- Alpha-beta with principal variation search
- Iterative deepening with aspiration windows
- Transposition table
- Pruning: null move, razoring, futility, reverse futility, late move, static exchange
- Late move reductions
- Singular extensions
- History: quiet, capture, continuation and pawn structure
- Eval correction history
- Lazy SMP for more threads, with shared history. A thread leaves a move for later while another one is at it

**Eval**

- NNUE: 768 inputs per side with 16 king buckets
- 1024 wide first layer with pairwise products
- Then 16 and 32 neuron layers per material bucket
- Integer inference with SIMD for avx2, avx-512 and neon

## Testing

```
make perft                   # move generator against known node counts
build/clever-girl2 bench     # fixed search, prints the node count
scripts/sprt.sh              # sprt the working tree against HEAD, needs fastchess
```

## Special thanks

Dr. Yihsiang Liow, the computer science professor who taught me programming.

## License

GPL-3.0, see `LICENSE`. The Syzygy probing code in `src/fathom` is MIT, see `src/fathom/LICENSE`.

<sub>Clever Girl 2 is a rewrite of [Clever Girl](https://github.com/SethKasmann/clever-girl).</sub>
