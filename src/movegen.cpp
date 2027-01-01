#include "movegen.h"

namespace
{

bitboard shift(bitboard b, int offset)
{
    return offset > 0 ? b << offset : b >> -offset;
}

// pawn moves to these squares, all by the same step. pinned ones stay on the pin line
void add_pawn_moves(move_sets& sets, bitboard targets, int step, int flag, bitboard pinned, int king_sq)
{
    while (pinned)
    {
        int from = pop_lsb(pinned);
        bitboard to = shift(bb(from), step);
        if (!(line_bb[king_sq][from] & to))
        {
            targets &= ~to;
        }
    }

    // same order as looping over all of them
    sets.add(targets & rank_1, pawn, step, promo_queen);
    sets.add(targets & ~rank_1 & ~rank_8, pawn, step, flag);
    sets.add(targets & rank_8, pawn, step, promo_queen);
}

bool attacked(const board& b, int sq, int by)
{
    return attackers_to(b, sq, occupied(b)) & b.colors[by];
}

// everything these pieces attack
bitboard attacks_of(int type, bitboard pieces, bitboard occ)
{
    bitboard squares = 0;
    while (pieces)
    {
        squares |= piece_attacks(type, pop_lsb(pieces), occ);
    }
    return squares;
}

}

bitboard attackers_to(const board& b, int sq, bitboard occ)
{
    bitboard bishops = b.pieces[bishop] | b.pieces[queen];
    bitboard rooks = b.pieces[rook] | b.pieces[queen];

    return (pawn_attacks[black][sq] & piece_bb(b, white, pawn))
         | (pawn_attacks[white][sq] & piece_bb(b, black, pawn))
         | (knight_attacks[sq] & b.pieces[knight])
         | (king_attacks[sq] & b.pieces[king])
         | (bishop_attacks(sq, occ) & bishops)
         | (rook_attacks(sq, occ) & rooks);
}

bool in_check(const board& b)
{
    return attacked(b, lsb(piece_bb(b, b.side, king)), b.side ^ 1);
}

attack_maps find_attacks(const board& b)
{
    int them = b.side ^ 1;
    bitboard occ = occupied(b);
    bitboard bishops = attacks_of(bishop, piece_bb(b, them, bishop), occ);
    bitboard queens = attacks_of(queen, piece_bb(b, them, queen), occ);
    attack_maps maps;
    maps.pawns = pawn_attack_map(piece_bb(b, them, pawn), them);
    maps.minors = attacks_of(knight, piece_bb(b, them, knight), occ) | bishops;
    maps.rooks = attacks_of(rook, piece_bb(b, them, rook), occ);
    maps.sliders = bishops | maps.rooks | queens;
    maps.all = maps.pawns | maps.minors | maps.sliders | king_attacks[lsb(piece_bb(b, them, king))];
    return maps;
}

void find_moves(const board& b, const attack_maps& attacks, move_sets& sets, bool captures_only)
{
    int us = b.side;
    int them = us ^ 1;
    bitboard occ = occupied(b);
    bitboard ours = b.colors[us];
    bitboard theirs = b.colors[them];
    int king_sq = lsb(piece_bb(b, us, king));
    bitboard targets = captures_only ? theirs : ~ours;

    // can't go where they attack, or back along the line of a check
    bitboard king_moves = king_attacks[king_sq] & targets & ~attacks.all;
    bitboard checkers = 0;
    if (attacks.all & bb(king_sq))
    {
        checkers = attackers_to(b, king_sq, occ) & theirs;
        for (bitboard lines = checkers & ~b.pieces[pawn] & ~b.pieces[knight]; lines;)
        {
            int from = pop_lsb(lines);
            king_moves &= ~line_bb[king_sq][from] | bb(from);
        }
    }
    sets.add(king_moves, king, king_sq, normal);

    // double check means only the king can move
    if (popcount(checkers) > 1)
    {
        return;
    }

    // in check the other pieces have to take the checker or block it
    bitboard check_mask = ~0ULL;
    if (checkers)
    {
        check_mask = between_bb[king_sq][lsb(checkers)] | checkers;
    }

    // an enemy slider that sees our king through exactly one of our pieces pins it
    bitboard pinned = 0;
    bitboard pinners = (bishop_attacks(king_sq, theirs) & (piece_bb(b, them, bishop) | piece_bb(b, them, queen)))
                     | (rook_attacks(king_sq, theirs) & (piece_bb(b, them, rook) | piece_bb(b, them, queen)));
    while (pinners)
    {
        bitboard blockers = between_bb[king_sq][pop_lsb(pinners)] & ours;
        if (popcount(blockers) == 1)
        {
            pinned |= blockers;
        }
    }

    for (int type = knight; type <= queen; type++)
    {
        bitboard pieces = piece_bb(b, us, type);
        while (pieces)
        {
            int from = pop_lsb(pieces);
            bitboard moves = piece_attacks(type, from, occ) & targets & check_mask;

            // a pinned piece can only slide along the pin
            if (pinned & bb(from))
            {
                moves &= line_bb[king_sq][from];
            }
            sets.add(moves, type, from, normal);
        }
    }

    // move all the pawns at once with shifts
    int up = us == white ? 8 : -8;
    bitboard third_rank = us == white ? rank_bb(a3) : rank_bb(a6);
    bitboard last_rank = us == white ? rank_8 : rank_1;
    bitboard pawns = piece_bb(b, us, pawn);
    bitboard empty = ~occ;

    bitboard single = shift(pawns, up) & empty;
    bitboard double_pushes = shift(single & third_rank, up) & empty & check_mask;

    // the only pushes that count as captures are promotions
    if (captures_only)
    {
        single &= last_rank;
        double_pushes = 0;
    }

    bitboard left_captures = shift(pawns & ~file_a, up - 1) & theirs & check_mask;
    bitboard right_captures = shift(pawns & ~file_h, up + 1) & theirs & check_mask;

    add_pawn_moves(sets, single & check_mask, up, normal, pinned & pawns, king_sq);
    add_pawn_moves(sets, double_pushes, 2 * up, double_push, pinned & pawns, king_sq);
    add_pawn_moves(sets, left_captures, up - 1, normal, pinned & pawns, king_sq);
    add_pawn_moves(sets, right_captures, up + 1, normal, pinned & pawns, king_sq);

    // ep is rare and has odd cases (two pawns leave the same rank) so just play it and check
    if (b.ep != no_square)
    {
        bitboard ep_pawns = pawn_attacks[them][b.ep] & pawns;
        while (ep_pawns)
        {
            int from = pop_lsb(ep_pawns);
            board next = b;
            make_move(next, encode_move(from, b.ep, en_passant));
            if (!attacked(next, king_sq, them))
            {
                sets.add(bb(b.ep), pawn, b.ep - from, en_passant);
            }
        }
    }

    // can't castle out of or through check
    // the king is always on e1 or e8 while there are castling rights left
    if (!checkers && !captures_only)
    {
        int kingside = us == white ? white_kingside : black_kingside;
        int queenside = us == white ? white_queenside : black_queenside;

        if ((b.castling & kingside) && !((occ | attacks.all) & (bb(king_sq + 1) | bb(king_sq + 2))))
        {
            sets.add(bb(king_sq + 2), king, king_sq, castle);
        }

        if ((b.castling & queenside)
            && !(occ & bb(king_sq - 3))
            && !((occ | attacks.all) & (bb(king_sq - 1) | bb(king_sq - 2))))
        {
            sets.add(bb(king_sq - 2), king, king_sq, castle);
        }
    }
}

void generate_moves(const board& b, move_list& list, bool captures_only)
{
    move_sets sets;
    find_moves(b, find_attacks(b), sets, captures_only);
    for (int i = 0; i < sets.size; i++)
    {
        const move_set& set = sets.sets[i];
        for (bitboard targets = set.to; targets;)
        {
            int to = pop_lsb(targets);
            int from = set.type == pawn ? to - set.from : set.from;
            list.add(encode_move(from, to, set.flag));
            if (set.flag == promo_queen)
            {
                list.add(encode_move(from, to, promo_knight));
                list.add(encode_move(from, to, promo_rook));
                list.add(encode_move(from, to, promo_bishop));
            }
        }
    }
}
