#include "movegen.h"

namespace
{

bitboard shift(bitboard b, int offset)
{
    return offset > 0 ? b << offset : b >> -offset;
}

// every pawn in targets moved by the same offset, so from is just to - offset
void add_pawn_moves(move_list& list, bitboard targets, int offset, int flag, bitboard pinned, int king_sq)
{
    while (targets)
    {
        int to = pop_lsb(targets);
        int from = to - offset;

        // a pinned pawn has to stay on the pin line
        if ((pinned & bb(from)) && !(line_bb[king_sq][from] & bb(to)))
        {
            continue;
        }

        if (rank_of(to) == 0 || rank_of(to) == 7)
        {
            list.add(encode_move(from, to, promo_queen));
            list.add(encode_move(from, to, promo_knight));
            list.add(encode_move(from, to, promo_rook));
            list.add(encode_move(from, to, promo_bishop));
        }
        else
        {
            list.add(encode_move(from, to, flag));
        }
    }
}

bool attacked(const board& b, int sq, int by)
{
    return attackers_to(b, sq, occupied(b)) & b.colors[by];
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
    int king_sq = lsb(piece_bb(b, b.side, king));
    return attackers_to(b, king_sq, occupied(b)) & b.colors[b.side ^ 1];
}

void generate_moves(const board& b, move_list& list, bool captures_only)
{
    int us = b.side;
    int them = us ^ 1;
    bitboard occ = occupied(b);
    bitboard ours = b.colors[us];
    bitboard theirs = b.colors[them];
    int king_sq = lsb(piece_bb(b, us, king));
    bitboard checkers = attackers_to(b, king_sq, occ) & theirs;
    bitboard targets = captures_only ? theirs : ~ours;

    // take the king off the board when testing its moves so it can't hide behind itself
    bitboard king_moves = king_attacks[king_sq] & targets;
    while (king_moves)
    {
        int to = pop_lsb(king_moves);
        if (!(attackers_to(b, to, occ ^ bb(king_sq)) & theirs))
        {
            list.add(encode_move(king_sq, to, normal));
        }
    }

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

            while (moves)
            {
                list.add(encode_move(from, pop_lsb(moves), normal));
            }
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

    add_pawn_moves(list, single & check_mask, up, normal, pinned, king_sq);
    add_pawn_moves(list, double_pushes, 2 * up, double_push, pinned, king_sq);
    add_pawn_moves(list, left_captures, up - 1, normal, pinned, king_sq);
    add_pawn_moves(list, right_captures, up + 1, normal, pinned, king_sq);

    // ep is rare and has odd cases (two pawns leave the same rank) so just play it and check
    if (b.ep != no_square)
    {
        bitboard ep_pawns = pawn_attacks[them][b.ep] & pawns;
        while (ep_pawns)
        {
            move m = encode_move(pop_lsb(ep_pawns), b.ep, en_passant);
            board next = b;
            make_move(next, m);
            if (!attacked(next, king_sq, them))
            {
                list.add(m);
            }
        }
    }

    // can't castle out of or through check
    // the king is always on e1 or e8 while there are castling rights left
    if (!checkers && !captures_only)
    {
        int kingside = us == white ? white_kingside : black_kingside;
        int queenside = us == white ? white_queenside : black_queenside;

        if ((b.castling & kingside)
            && !(occ & (bb(king_sq + 1) | bb(king_sq + 2)))
            && !attacked(b, king_sq + 1, them)
            && !attacked(b, king_sq + 2, them))
        {
            list.add(encode_move(king_sq, king_sq + 2, castle));
        }

        if ((b.castling & queenside)
            && !(occ & (bb(king_sq - 1) | bb(king_sq - 2) | bb(king_sq - 3)))
            && !attacked(b, king_sq - 1, them)
            && !attacked(b, king_sq - 2, them))
        {
            list.add(encode_move(king_sq, king_sq - 2, castle));
        }
    }
}
