#pragma once

#include "board.h"

// pieces of both colors attacking sq
bitboard attackers_to(const board& b, int sq, bitboard occ);

bool in_check(const board& b);

// squares the side not to move attacks, own pieces included
struct attack_maps
{
    bitboard pawns;
    bitboard minors;
    bitboard rooks;
    bitboard sliders;
    bitboard all;
};

attack_maps find_attacks(const board& b);

// everywhere one piece can go. pawns are grouped by step, from is the step then
struct move_set
{
    bitboard to;
    int8_t type;
    int8_t from;
    int8_t flag;
};

struct move_sets
{
    // 15 pieces and the king, 2 castles, 4 pawn steps with and without promotion, 2 ep
    move_set sets[28];
    int size = 0;

    void add(bitboard to, int type, int from, int flag)
    {
        sets[size] = {to, int8_t(type), int8_t(from), int8_t(flag)};
        size += to != 0;
    }
};

// every legal move. captures_only gives captures, promotions and ep, for quiescence search
void find_moves(const board& b, const attack_maps& theirs, move_sets& sets, bool captures_only);

// same but as a list
void generate_moves(const board& b, move_list& list, bool captures_only = false);
