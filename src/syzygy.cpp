#include "syzygy.h"

extern "C"
{
#include "fathom/tbprobe.h"
}

namespace
{

// our move flag given fathom's promotion code
int promo_flag(unsigned promotes)
{
    switch (promotes)
    {
    case TB_PROMOTES_KNIGHT:
        return promo_knight;
    case TB_PROMOTES_BISHOP:
        return promo_bishop;
    case TB_PROMOTES_ROOK:
        return promo_rook;
    case TB_PROMOTES_QUEEN:
        return promo_queen;
    default:
        return normal;
    }
}

// fathom's root result as a move of ours, the flag is only right for en passant and promotions
move result_move(unsigned result)
{
    int from = (result & TB_RESULT_FROM_MASK) >> TB_RESULT_FROM_SHIFT;
    int to = (result & TB_RESULT_TO_MASK) >> TB_RESULT_TO_SHIFT;
    unsigned promotes = (result & TB_RESULT_PROMOTES_MASK) >> TB_RESULT_PROMOTES_SHIFT;
    unsigned ep_flag = (result & TB_RESULT_EP_MASK) >> TB_RESULT_EP_SHIFT;
    return encode_move(from, to, ep_flag ? en_passant : promo_flag(promotes));
}

// fathom's 5-way wdl as our 3-way (cursed and blessed count as draws since we score with the 50
// move rule anyway)
int wdl_to_score(unsigned wdl)
{
    switch (wdl)
    {
    case TB_WIN:
        return tb_win;
    case TB_LOSS:
        return tb_loss;
    case TB_DRAW:
    case TB_CURSED_WIN:
    case TB_BLESSED_LOSS:
        return tb_draw;
    default:
        return tb_fail;
    }
}

}

int syzygy_init(const char* path)
{
    if (!tb_init(path))
    {
        return 0;
    }
    return int(TB_LARGEST);
}

int syzygy_probe_wdl(const board& b)
{
    // the tables only answer for positions with no castling rights and a fresh fifty move count
    if (TB_LARGEST == 0 || popcount(occupied(b)) > int(TB_LARGEST) || b.castling || b.halfmove)
    {
        return tb_fail;
    }
    unsigned ep = b.ep == no_square ? 0 : b.ep;
    unsigned result = tb_probe_wdl(
        b.colors[white],
        b.colors[black],
        b.pieces[king],
        b.pieces[queen],
        b.pieces[rook],
        b.pieces[bishop],
        b.pieces[knight],
        b.pieces[pawn],
        0,
        0,
        ep,
        b.side == white);
    if (result == TB_RESULT_FAILED)
    {
        return tb_fail;
    }
    return wdl_to_score(result);
}

int syzygy_probe_root(const board& b, move& out_move, move_list& holds)
{
    if (TB_LARGEST == 0 || popcount(occupied(b)) > int(TB_LARGEST) || b.castling)
    {
        return tb_fail;
    }
    unsigned ep = b.ep == no_square ? 0 : b.ep;
    unsigned results[TB_MAX_MOVES];
    unsigned result = tb_probe_root(
        b.colors[white],
        b.colors[black],
        b.pieces[king],
        b.pieces[queen],
        b.pieces[rook],
        b.pieces[bishop],
        b.pieces[knight],
        b.pieces[pawn],
        b.halfmove,
        0,
        ep,
        b.side == white,
        results);
    if (result == TB_RESULT_FAILED)
    {
        return tb_fail;
    }
    out_move = result_move(result);

    // fathom picks one of the drawing moves at random, the search can do better with the whole list
    if ((result & TB_RESULT_WDL_MASK) == TB_DRAW)
    {
        for (int i = 0; results[i] != TB_RESULT_FAILED; i++)
        {
            if ((results[i] & TB_RESULT_WDL_MASK) == TB_DRAW)
            {
                holds.add(result_move(results[i]));
            }
        }
    }
    return wdl_to_score(result & TB_RESULT_WDL_MASK);
}
