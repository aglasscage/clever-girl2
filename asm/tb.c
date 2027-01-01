// the tablebase library behind three plain functions the assembly can call
#include "../src/fathom/tbprobe.h"

// the assembly hands over arguments the same way everywhere
#ifdef _WIN32
#define FROM_ASM __attribute__((sysv_abi))
#else
#define FROM_ASM
#endif

// positions with up to this many pieces are in the tables at path, 0 without any
FROM_ASM int tb_load(const char* path)
{
    return tb_init(path) ? (int)TB_LARGEST : 0;
}

// 1 a win for the side to move, 0 a draw, -1 a loss, -2 not known. won or lost only without the fifty move rule is a draw
static int verdict(unsigned wdl)
{
    switch (wdl)
    {
    case TB_WIN:
        return 1;
    case TB_LOSS:
        return -1;
    case TB_DRAW:
    case TB_CURSED_WIN:
    case TB_BLESSED_LOSS:
        return 0;
    default:
        return -2;
    }
}

// bb: pawns to kings, then white and black. ep: 64 for none
FROM_ASM int tb_wdl(const uint64_t* bb, int white, int ep)
{
    unsigned r = tb_probe_wdl(bb[6], bb[7], bb[5], bb[4], bb[3], bb[2], bb[1], bb[0], 0, 0, ep == 64 ? 0 : ep, white);
    return r == TB_RESULT_FAILED ? -2 : verdict(r);
}

// a move the way the engine writes it: to, from, 4 to 7 on top for a knight to a queen
static uint16_t our_move(unsigned r)
{
    unsigned p = TB_GET_PROMOTES(r);
    return (uint16_t)(TB_GET_TO(r) | TB_GET_FROM(r) << 6 | (p ? 8 - p : 0) << 12);
}

// the position we have to move in. 2: a plain draw, out has every move that holds it. 1, 0, -1: play out[0]. -2 not known.
// out needs room for TB_MAX_MOVES, a 0 comes after the last
FROM_ASM int tb_root(const uint64_t* bb, int white, int ep, int halfmove, uint16_t* out)
{
    unsigned all[TB_MAX_MOVES];
    unsigned r = tb_probe_root(bb[6], bb[7], bb[5], bb[4], bb[3], bb[2], bb[1], bb[0], halfmove, 0, ep == 64 ? 0 : ep, white, all);
    int n = 0;
    if (r == TB_RESULT_FAILED)
    {
        return -2;
    }
    if (TB_GET_WDL(r) != TB_DRAW)
    {
        out[0] = our_move(r);
        out[1] = 0;
        return verdict(TB_GET_WDL(r));
    }
    for (int i = 0; all[i] != TB_RESULT_FAILED; i++)
    {
        if (TB_GET_WDL(all[i]) == TB_DRAW)
        {
            out[n++] = our_move(all[i]);
        }
    }
    out[n] = 0;
    return 2;
}
