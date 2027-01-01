#pragma once

#include <array>
#include <bit>
#include <span>

#include "types.h"

constexpr bitboard file_a = 0x0101010101010101ULL;
constexpr bitboard file_h = file_a << 7;
constexpr bitboard rank_1 = 0xffULL;
constexpr bitboard rank_8 = rank_1 << 56;

constexpr bitboard bb(int sq)
{
    return 1ULL << sq;
}

constexpr bitboard file_bb(int sq)
{
    return file_a << file_of(sq);
}

constexpr bitboard rank_bb(int sq)
{
    return rank_1 << (8 * rank_of(sq));
}

constexpr int lsb(bitboard b)
{
    return std::countr_zero(b);
}

constexpr int popcount(bitboard b)
{
    return std::popcount(b);
}

constexpr int pop_lsb(bitboard& b)
{
    int sq = lsb(b);
    b &= b - 1;
    return sq;
}

struct offset
{
    int file;
    int rank;
};

// no_square if the step goes off the board
constexpr int step(int sq, offset off)
{
    int file = file_of(sq) + off.file;
    int rank = rank_of(sq) + off.rank;
    if (file < 0 || file > 7 || rank < 0 || rank > 7)
    {
        return no_square;
    }
    return 8 * rank + file;
}

constexpr std::array<bitboard, 64> leaper_table(std::span<const offset> offsets)
{
    std::array<bitboard, 64> table{};
    for (int sq = 0; sq < 64; sq++)
    {
        for (offset off : offsets)
        {
            int to = step(sq, off);
            if (to != no_square)
            {
                table[sq] |= bb(to);
            }
        }
    }
    return table;
}

constexpr offset knight_offsets[] = {{1, 2}, {2, 1}, {2, -1}, {1, -2}, {-1, -2}, {-2, -1}, {-2, 1}, {-1, 2}};
constexpr offset king_offsets[] = {{1, 0}, {1, 1}, {0, 1}, {-1, 1}, {-1, 0}, {-1, -1}, {0, -1}, {1, -1}};
constexpr offset white_pawn_offsets[] = {{-1, 1}, {1, 1}};
constexpr offset black_pawn_offsets[] = {{-1, -1}, {1, -1}};

constexpr std::array<bitboard, 64> knight_attacks = leaper_table(knight_offsets);
constexpr std::array<bitboard, 64> king_attacks = leaper_table(king_offsets);
constexpr std::array<bitboard, 64> pawn_attacks[2] = {leaper_table(white_pawn_offsets), leaper_table(black_pawn_offsets)};

struct magic
{
    bitboard mask;
    uint64_t number;
    int shift;
    bitboard* attacks;
};

inline magic bishop_magics[64];
inline magic rook_magics[64];

// squares strictly between two squares and the whole line through them
// both are 0 when the squares aren't on the same rank, file or diagonal
inline bitboard between_bb[64][64];
inline bitboard line_bb[64][64];

void init_bitboards();

inline uint64_t slider_index(const magic& m, bitboard occ)
{
    return ((occ & m.mask) * m.number) >> m.shift;
}

inline bitboard bishop_attacks(int sq, bitboard occ)
{
    const magic& m = bishop_magics[sq];
    return m.attacks[slider_index(m, occ)];
}

inline bitboard rook_attacks(int sq, bitboard occ)
{
    const magic& m = rook_magics[sq];
    return m.attacks[slider_index(m, occ)];
}

inline bitboard queen_attacks(int sq, bitboard occ)
{
    return bishop_attacks(sq, occ) | rook_attacks(sq, occ);
}

// not for pawns since their attacks depend on color
inline bitboard piece_attacks(int type, int sq, bitboard occ)
{
    switch (type)
    {
    case knight:
        return knight_attacks[sq];
    case bishop:
        return bishop_attacks(sq, occ);
    case rook:
        return rook_attacks(sq, occ);
    case queen:
        return queen_attacks(sq, occ);
    case king:
        return king_attacks[sq];
    default:
        return 0;
    }
}

// squares the pawns of one side attack
constexpr bitboard pawn_attack_map(bitboard p, int color)
{
    if (color == white)
    {
        return ((p << 7) & ~file_h) | ((p << 9) & ~file_a);
    }
    return ((p >> 9) & ~file_h) | ((p >> 7) & ~file_a);
}
