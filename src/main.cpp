#include <cstdlib>
#include <string>

#include "bench.h"
#include "bitboard.h"
#include "datagen.h"
#include "nnue.h"
#include "search.h"
#include "tt.h"
#include "uci.h"

int main(int argc, char* argv[])
{
    init_bitboards();
    init_search();
    init_nnue();
    // datagen and the other tools run at 16 mb, uci_loop sets the default the gui sees
    tt_resize(16);

    // testing tools run "clever-girl2 bench" to get the node count
    if (argc > 1 && std::string(argv[1]) == "bench")
    {
        bench();
        return 0;
    }

    // clever-girl2 datagen <file> <games> <seed> [soft nodes]
    if (argc > 4 && std::string(argv[1]) == "datagen")
    {
        datagen(argv[2], std::atoi(argv[3]), std::strtoull(argv[4], nullptr, 10), argc > 5 ? std::strtoull(argv[5], nullptr, 10) : 0);
        return 0;
    }

    // clever-girl2 convert <text file> <binary file>
    if (argc > 3 && std::string(argv[1]) == "convert")
    {
        convert(argv[2], argv[3]);
        return 0;
    }

    uci_loop();
}
