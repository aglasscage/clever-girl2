#pragma once

#include "board.h"

// pieces of both colors attacking sq
bitboard attackers_to(const board& b, int sq, bitboard occ);

bool in_check(const board& b);

// captures_only gives captures, promotions and ep, for quiescence search
void generate_moves(const board& b, move_list& list, bool captures_only = false);
