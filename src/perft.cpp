#include "movegen.h"
#include "perft.h"

uint64_t perft(const board& b, int depth)
{
    if (depth == 0)
    {
        return 1;
    }

    move_list list;
    generate_moves(b, list);

    // moves are all legal so the last ply is just the count
    if (depth == 1)
    {
        return list.size;
    }

    uint64_t nodes = 0;
    for (move m : list)
    {
        board next = b;
        make_move(next, m);
        nodes += perft(next, depth - 1);
    }
    return nodes;
}
