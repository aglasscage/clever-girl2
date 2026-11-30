#include <chrono>
#include <iostream>
#include <string>

#include "../src/perft.h"

struct perft_test
{
    std::string fen;
    int depth;
    uint64_t nodes;
};

// standard perft positions with counts from the chess programming wiki
const perft_test tests[] = {
    {"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", 6, 119060324},
    {"r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", 5, 193690690},
    {"8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", 7, 178633661},
    {"r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", 5, 15833292},
    {"rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", 5, 89941194},
    {"r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10", 5, 164075551},
};

int main()
{
    init_bitboards();

    int failed = 0;
    uint64_t total_nodes = 0;
    auto start = std::chrono::steady_clock::now();

    for (const perft_test& test : tests)
    {
        uint64_t nodes = perft(from_fen(test.fen), test.depth);
        total_nodes += nodes;

        if (nodes == test.nodes)
        {
            std::cout << "ok    ";
        }
        else
        {
            std::cout << "FAIL  ";
            failed++;
        }
        std::cout << test.fen << "  depth " << test.depth << "  " << nodes << " (expected " << test.nodes << ")\n";
    }

    double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    std::cout << total_nodes << " nodes in " << seconds << "s, " << int(total_nodes / seconds / 1000000) << "M nps\n";

    return failed;
}
