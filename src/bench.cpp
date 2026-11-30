#include <chrono>
#include <iostream>
#include <string>
#include <vector>

#include "bench.h"
#include "search.h"
#include "tt.h"

namespace
{

// raise this as the search gets faster, bench should take about a second
constexpr int bench_depth = 11;

// the node count depends on the table size, so bench runs at 16 mb whatever Hash is set to
constexpr int bench_hash_mb = 16;

const std::string bench_fens[] = {
    "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
    "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
    "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
    "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
    "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
    "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10",
    "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3",
    "r1bq1rk1/pp2bppp/2n1pn2/3p4/2PP4/2N1PN2/PP3PPP/R2QKB1R w KQ - 0 8",
    "r3r1k1/1pq2ppp/p1pb4/3n4/3P4/2N1B3/PPQ2PPP/R4RK1 w - - 0 16",
    "2r3k1/pp3ppp/4p3/3pP3/3P4/P4N2/1P3PPP/2R3K1 w - - 0 25",
    "6k1/6p1/8/6KQ/1r6/q2b4/8/8 w - - 0 1",
    "8/5pk1/6p1/7p/7P/6P1/5PK1/8 w - - 0 50",
    "8/8/4kpp1/3p4/p2P3P/P3K1P1/8/8 w - - 0 1",
    "4k3/8/8/8/8/8/4P3/4K3 w - - 0 1",
};

}

void bench()
{
    // start from nothing so the count is the same every run
    tt_resize(bench_hash_mb);
    clear_search();
    stop_requested = false;

    search_limits limits;
    limits.depth = bench_depth;
    limits.silent = true;

    uint64_t nodes = 0;
    auto start = std::chrono::steady_clock::now();

    for (const std::string& fen : bench_fens)
    {
        board b = from_fen(fen);
        std::vector<uint64_t> keys = {b.key};
        nodes += search(b, keys, limits).nodes;
    }

    double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    std::cout << nodes << " nodes " << uint64_t(nodes / seconds) << " nps" << std::endl;
}
