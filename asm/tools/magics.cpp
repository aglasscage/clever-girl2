// finds a multiplier per square that sends every blocker set to a slot of its own (or one with the same
// attacks) after a fixed shift: 512 slots a square for bishops, 4096 for rooks. prints them for magics.inc
#include <cstdint>
#include <cstdio>
#include <vector>
static uint64_t slide(int sq, uint64_t occ, const int (*d)[2], bool inner)
{
    uint64_t a = 0;
    for (int k = 0; k < 4; k++)
    {
        int x = sq % 8 + d[k][0], y = sq / 8 + d[k][1];
        while (x >= 0 && x < 8 && y >= 0 && y < 8)
        {
            if (inner && (x + d[k][0] < 0 || x + d[k][0] > 7 || y + d[k][1] < 0 || y + d[k][1] > 7)) break;
            a |= 1ull << (y * 8 + x);
            if (occ >> (y * 8 + x) & 1) break;
            x += d[k][0]; y += d[k][1];
        }
    }
    return a;
}
static uint64_t state = 0x1f83d9abfb41bd6bull;
static uint64_t next() { state ^= state >> 12; state ^= state << 25; state ^= state >> 27; return state * 0x2545f4914f6cdd1dull; }
int main()
{
    static const int dirs[2][4][2] = {{{1, 1}, {1, -1}, {-1, 1}, {-1, -1}}, {{1, 0}, {-1, 0}, {0, 1}, {0, -1}}};
    for (int kind = 0; kind < 2; kind++)
    {
        int shift = kind ? 52 : 55;
        for (int sq = 0; sq < 64; sq++)
        {
            uint64_t mask = slide(sq, 0, dirs[kind], true), occ = 0;
            std::vector<uint64_t> sets, hits;
            do { sets.push_back(occ); hits.push_back(slide(sq, occ, dirs[kind], false)); occ = (occ - mask) & mask; } while (occ);
            std::vector<uint64_t> table(1 << (64 - shift));
            for (;;)
            {
                uint64_t m = next() & next() & next();
                bool ok = true;
                std::fill(table.begin(), table.end(), 0);
                for (size_t i = 0; i < sets.size() && ok; i++)
                {
                    uint64_t& slot = table[sets[i] * m >> shift];
                    if (!slot) slot = hits[i];
                    else ok = slot == hits[i];
                }
                if (ok) { printf("    .quad   0x%016llx, 0x%016llx\n", (unsigned long long)mask, (unsigned long long)m); break; }
            }
        }
    }
}
