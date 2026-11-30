#pragma once

#include <string>

#include "types.h"

// a move fits in 16 bits
//   bits 0-5    from square (0-63)
//   bits 6-11   to square (0-63)
//   bits 12-15  flag from the enum below
using move = uint16_t;

constexpr move no_move = 0;

enum
{
    normal,
    double_push,
    en_passant,
    castle,
    promo_knight,
    promo_bishop,
    promo_rook,
    promo_queen
};

constexpr move encode_move(int from, int to, int flag)
{
    return from | (to << 6) | (flag << 12);
}

constexpr int from_sq(move m)
{
    return m & 63;
}

constexpr int to_sq(move m)
{
    return (m >> 6) & 63;
}

constexpr int flag_of(move m)
{
    return m >> 12;
}

constexpr bool is_promotion(move m)
{
    return flag_of(m) >= promo_knight;
}

constexpr int promo_type(move m)
{
    return flag_of(m) - promo_knight + knight;
}

inline std::string move_to_uci(move m)
{
    const std::string promo_chars = "nbrq";

    std::string s = square_name(from_sq(m)) + square_name(to_sq(m));
    if (is_promotion(m))
    {
        s += promo_chars[flag_of(m) - promo_knight];
    }
    return s;
}

struct move_list
{
    // 218 is the most legal moves any position has
    move moves[256];
    int size = 0;

    void add(move m)
    {
        moves[size++] = m;
    }

    move* begin()
    {
        return moves;
    }

    move* end()
    {
        return moves + size;
    }
};
