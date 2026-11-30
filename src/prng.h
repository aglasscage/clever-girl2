#pragma once

#include <cstdint>

// small fast random number generator, shifts and xors scramble the state each call
struct prng
{
    uint64_t state;

    constexpr uint64_t next()
    {
        state ^= state >> 12;
        state ^= state << 25;
        state ^= state >> 27;
        return state * 0x2545f4914f6cdd1dULL;
    }

    // random number with only a few bits set
    constexpr uint64_t sparse()
    {
        return next() & next() & next();
    }
};
