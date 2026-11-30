#include <algorithm>
#include <cstring>

#include "memory.h"
#include "tt.h"

namespace
{

// alloc_table starts it on a 2 mb boundary, so the four slots a key can use are always one cache line
tt_entry* table;

// table size is a power of two so key & mask picks the slot
uint64_t mask;

uint8_t generation;

// key is stored xored with the other 8 bytes so an entry half written by two threads fails the key check
static_assert(sizeof(tt_entry) == 16, "the key check covers exactly the 8 bytes after the key");

uint64_t data_bits(const tt_entry& entry)
{
    uint64_t data;
    std::memcpy(&data, reinterpret_cast<const char*>(&entry) + sizeof(entry.key), sizeof(data));
    return data;
}

uint64_t key_of(const tt_entry& entry)
{
    return entry.key ^ data_bits(entry);
}

// the first of the four slots a key can use
tt_entry* bucket_of(uint64_t key)
{
    return &table[key & mask & ~3ULL];
}

}

void tt_resize(int mb)
{
    uint64_t count = 1;
    while (count * 2 * sizeof(tt_entry) <= uint64_t(mb) * 1024 * 1024)
    {
        count *= 2;
    }
    free_table(table);

    // a size the machine can't give is halved until it fits, so a big Hash on a small machine still plays
    table = static_cast<tt_entry*>(alloc_table(count * sizeof(tt_entry)));
    while (table == nullptr && count > 1)
    {
        count /= 2;
        table = static_cast<tt_entry*>(alloc_table(count * sizeof(tt_entry)));
    }
    mask = count - 1;
}

void tt_clear()
{
    std::fill(table, table + mask + 1, tt_entry{});
}

void tt_new_search()
{
    generation++;
}

void tt_prefetch(uint64_t key)
{
    __builtin_prefetch(bucket_of(key));
}

bool tt_probe(uint64_t key, tt_entry& entry)
{
    tt_entry* bucket = bucket_of(key);
    for (int i = 0; i < 4; i++)
    {
        entry = bucket[i];
        if (key_of(entry) == key)
        {
            entry.key = key;
            return true;
        }
    }
    return false;
}

void tt_store(uint64_t key, move best, int score, int depth, int bound)
{
    // keep the slot that already has this key, else replace the least useful of the four
    tt_entry* bucket = bucket_of(key);
    int slot = 0;
    int least = 1000;
    for (int i = 0; i < 4; i++)
    {
        if (key_of(bucket[i]) == key)
        {
            slot = i;
            break;
        }
        int worth = bucket[i].depth - (bucket[i].age != generation ? 16 : 0);
        if (worth < least)
        {
            slot = i;
            least = worth;
        }
    }
    tt_entry here = bucket[slot];

    // a deeper result from this same search is worth more than a shallow new one,
    // unless the new one is an exact score. anything from an older search can go
    if (key_of(here) != 0 && here.age == generation && depth < here.depth - 2 && bound != exact_bound)
    {
        return;
    }

    // don't lose a good move just because this search didn't find one
    if (best == no_move && key_of(here) == key)
    {
        best = here.best;
    }

    tt_entry entry{};
    entry.best = best;
    entry.score = score;
    entry.depth = std::min(depth, 127);
    entry.bound = bound;
    entry.age = generation;
    entry.key = key ^ data_bits(entry);
    bucket[slot] = entry;
}
