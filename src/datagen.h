#pragma once

#include <cstdint>
#include <string>

// plays self-play games and writes training positions to file, one per line:
//   fen | score | result | eval
// score is the search score and eval the static eval, both from white's point of view.
// result is 1 for a white win, 0.5 for a draw, 0 for a black win
// soft_nodes 0 searches a hard 5000 nodes a move, anything else that many nodes softly
void datagen(const std::string& file, int games, uint64_t seed, uint64_t soft_nodes = 0);

// turns datagen text into the packed binary format the trainer reads, 32 bytes a position:
//   8   occupied squares
//   16  piece on each occupied square in square order, 4 bits each
//   2   score, white's point of view
//   2   static eval, white's point of view
//   1   result: 0 black won, 1 draw, 2 white won
//   1   side to move
//   2   unused, 0 (older data has a quiescence score here)
void convert(const std::string& in_file, const std::string& out_file);
