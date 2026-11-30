#include "bitboard.h"
#include "prng.h"

namespace
{

bitboard bishop_table[5248];
bitboard rook_table[102400];

constexpr offset bishop_offsets[] = {{1, 1}, {1, -1}, {-1, 1}, {-1, -1}};
constexpr offset rook_offsets[] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}};

// reseed at each rank with these to find the magics fast
// picked by trying seeds 1 to 20000 and keeping the quickest per rank
constexpr uint64_t rank_seeds[] = {13533, 13685, 5026, 2205, 9084, 2078, 17463, 30};

bitboard slow_slider_attacks(int sq, bitboard occ, std::span<const offset> offsets)
{
    bitboard attacks = 0;
    for (offset off : offsets)
    {
        for (int to = step(sq, off); to != no_square; to = step(to, off))
        {
            attacks |= bb(to);
            if (occ & bb(to))
            {
                break;
            }
        }
    }
    return attacks;
}

void init_slider(magic* magics, std::span<bitboard> table, std::span<const offset> offsets)
{
    bitboard blockers[4096];
    bitboard attacks[4096];

    // which attempt last wrote each slot so we never have to clear the table
    int written_by[4096] = {};
    int attempt = 0;

    prng rng{};
    for (int sq = 0; sq < 64; sq++)
    {
        if (file_of(sq) == 0)
        {
            rng.state = rank_seeds[rank_of(sq)];
        }

        magic& m = magics[sq];

        // edge squares can't block anything past them so leave them out
        bitboard edges = ((rank_1 | rank_8) & ~rank_bb(sq)) | ((file_a | file_h) & ~file_bb(sq));
        m.mask = slow_slider_attacks(sq, 0, offsets) & ~edges;
        m.shift = 64 - popcount(m.mask);
        m.attacks = table.data();

        // (occ - mask) & mask steps through every subset of the mask
        int size = 0;
        bitboard occ = 0;
        do
        {
            blockers[size] = occ;
            attacks[size] = slow_slider_attacks(sq, occ, offsets);
            size++;
            occ = (occ - m.mask) & m.mask;
        } while (occ);

        bool found = false;
        while (!found)
        {
            // sparse numbers make better magics
            m.number = rng.sparse();

            // cheap check that throws out most bad numbers
            if (popcount((m.mask * m.number) >> 56) < 6)
            {
                continue;
            }

            // two blocker sets can share a slot if their attacks match
            attempt++;
            found = true;
            for (int i = 0; i < size && found; i++)
            {
                uint64_t idx = slider_index(m, blockers[i]);
                if (written_by[idx] != attempt)
                {
                    written_by[idx] = attempt;
                    m.attacks[idx] = attacks[i];
                }
                else if (m.attacks[idx] != attacks[i])
                {
                    found = false;
                }
            }
        }

        table = table.subspan(size);
    }
}

void init_lines()
{
    for (int sq1 = 0; sq1 < 64; sq1++)
    {
        for (int sq2 = 0; sq2 < 64; sq2++)
        {
            if (bishop_attacks(sq1, 0) & bb(sq2))
            {
                line_bb[sq1][sq2] = (bishop_attacks(sq1, 0) & bishop_attacks(sq2, 0)) | bb(sq1) | bb(sq2);
                between_bb[sq1][sq2] = bishop_attacks(sq1, bb(sq2)) & bishop_attacks(sq2, bb(sq1));
            }
            else if (rook_attacks(sq1, 0) & bb(sq2))
            {
                line_bb[sq1][sq2] = (rook_attacks(sq1, 0) & rook_attacks(sq2, 0)) | bb(sq1) | bb(sq2);
                between_bb[sq1][sq2] = rook_attacks(sq1, bb(sq2)) & rook_attacks(sq2, bb(sq1));
            }
        }
    }
}

}

void init_bitboards()
{
    init_slider(bishop_magics, bishop_table, bishop_offsets);
    init_slider(rook_magics, rook_table, rook_offsets);
    init_lines();
}
