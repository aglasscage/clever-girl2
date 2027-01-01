#pragma once

#include "prng.h"

struct zobrist_keys
{
    // no_piece is all zeros so make_move needs no branch
    uint64_t pieces[13][64];
    uint64_t castling[16];
    uint64_t ep_file[8];
    uint64_t side;
};

constexpr zobrist_keys make_zobrist_keys()
{
    // any nonzero seed works
    prng rng{0x7a3c9e15d2b84f61ULL};
    zobrist_keys keys{};

    for (int piece = 0; piece < 12; piece++)
    {
        for (int sq = 0; sq < 64; sq++)
        {
            keys.pieces[piece][sq] = rng.next();
        }
    }

    for (int i = 0; i < 16; i++)
    {
        keys.castling[i] = rng.next();
    }

    for (int file = 0; file < 8; file++)
    {
        keys.ep_file[file] = rng.next();
    }

    keys.side = rng.next();
    return keys;
}

constexpr zobrist_keys zobrist = make_zobrist_keys();
