#pragma once

#include <cstdint>
#include <string>
#include <string_view>

using bitboard = uint64_t;

enum
{
    white,
    black
};

enum
{
    pawn,
    knight,
    bishop,
    rook,
    queen,
    king
};

enum
{
    a1, b1, c1, d1, e1, f1, g1, h1,
    a2, b2, c2, d2, e2, f2, g2, h2,
    a3, b3, c3, d3, e3, f3, g3, h3,
    a4, b4, c4, d4, e4, f4, g4, h4,
    a5, b5, c5, d5, e5, f5, g5, h5,
    a6, b6, c6, d6, e6, f6, g6, h6,
    a7, b7, c7, d7, e7, f7, g7, h7,
    a8, b8, c8, d8, e8, f8, g8, h8,
    no_square
};

// a piece is color and type together: white pawn = 0 ... black king = 11
constexpr int no_piece = 12;

constexpr int make_piece(int color, int type)
{
    return 6 * color + type;
}

constexpr int color_of(int piece)
{
    return piece / 6;
}

constexpr int type_of(int piece)
{
    return piece % 6;
}

constexpr int file_of(int sq)
{
    return sq & 7;
}

constexpr int rank_of(int sq)
{
    return sq >> 3;
}

inline std::string square_name(int sq)
{
    std::string name;
    name += char('a' + file_of(sq));
    name += char('1' + rank_of(sq));
    return name;
}

inline int parse_square(std::string_view name)
{
    return 8 * (name[1] - '1') + (name[0] - 'a');
}
