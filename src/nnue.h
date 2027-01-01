#pragma once

#include "board.h"

constexpr int hidden_size = 1024;

// each side's first layer has its own weights for where its king is (king_layout_16 in nnue.cpp),
// with the board mirrored when it's on the e-h side
constexpr int king_buckets = 16;

// first layer for both sides, one per ply. 64 byte aligned so vector loads don't split a cache line
struct alignas(64) accumulator
{
    int16_t values[2][hidden_size];

    // whose values to use, after a null move that's the parent's. null until an eval needs them
    const accumulator* source;
    accumulator* parent;
    const board* before;
    move played;
};

// loads the net built into the binary, call once at startup
void init_nnue();

void refresh(accumulator& acc, const board& b);

// child is parent after m, no_move for a null move. b is the position before m, it's kept by pointer
void update(accumulator& child, accumulator& parent, const board& b, move m);

// from the side to move's point of view, in centipawns
int nnue_evaluate(accumulator& acc, const board& b);
