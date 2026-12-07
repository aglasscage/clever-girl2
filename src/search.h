#pragma once

#include <atomic>
#include <vector>

#include "board.h"

struct search_limits
{
    int depth = 0;
    int movetime = 0;
    uint64_t nodes = 0;
    // no new iteration once this many nodes are searched, for datagen
    uint64_t soft_nodes = 0;
    int time[2] = {0, 0};
    int inc[2] = {0, 0};
    int movestogo = 0;
    bool has_clock = false;
    bool infinite = false;

    // no info or bestmove output, for bench and datagen
    bool silent = false;
};

struct search_result
{
    move best;
    int score;
    uint64_t nodes;
};

// set from the uci thread to make the search finish up
inline std::atomic<bool> stop_requested = false;

// milliseconds kept back from every move for the gui and the os, the Move Overhead option
inline int move_overhead = 10;

// game_keys holds every position of the game so far, for spotting repetitions.
// prints info lines while it goes and bestmove at the end, unless limits.silent is set
search_result search(const board& b, const std::vector<uint64_t>& game_keys, const search_limits& limits);

// sets up the search's tables, call once at startup
void init_search();

// how many threads search together (the Threads option), the main one included
void set_threads(int count);

// forget everything learned, for a new game
void clear_search();
