#pragma once

#include "board.h"

constexpr int hidden_size = 1024;

// each side's first layer has its own weights for where its king is (king_layout_16 in nnue.cpp),
// with the board mirrored when it's on the e-h side
constexpr int king_buckets = 16;

// first layer for both sides, one per ply, updated from the parent with just the pieces that moved.
// 64 byte aligned so vector loads don't split a cache line
struct alignas(64) accumulator
{
    int16_t values[2][hidden_size];
};

// loads the net built into the binary, call once at startup
void init_nnue();

void refresh(accumulator& acc, const board& b);

// child is parent after m is played in b (b is the position before the move)
void update(accumulator& child, const accumulator& parent, const board& b, move m);

// from the side to move's point of view, in centipawns
int nnue_evaluate(const accumulator& acc, const board& b);
