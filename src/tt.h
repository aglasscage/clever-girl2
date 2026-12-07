#pragma once

#include <cstdint>

#include "move.h"

// upper: real score is at most this, lower: at least this, exact: this
enum
{
    upper_bound = 1,
    lower_bound = 2,
    exact_bound = 3
};

// padded to 16 bytes so four entries fill one cache line
struct alignas(16) tt_entry
{
    uint64_t key;
    move best;
    int16_t score;
    int8_t depth;
    uint8_t bound;

    // which search wrote this, so leftovers from earlier moves can be replaced
    uint8_t age;
};

void tt_resize(int mb);
void tt_clear();

// call at the start of every search
void tt_new_search();

bool tt_probe(uint64_t key, tt_entry& entry);
void tt_store(uint64_t key, move best, int score, int depth, int bound);

// starts loading key's slot into the cache, so the probe in the child doesn't wait on memory
void tt_prefetch(uint64_t key);
