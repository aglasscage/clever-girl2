#include "eval.h"
#include "movegen.h"
#include "see.h"

bool see_at_least(const board& b, const attack_maps& theirs, move m, int threshold)
{
    int from = from_sq(m);
    int to = to_sq(m);

    if (flag_of(m) == castle)
    {
        return threshold <= 0;
    }

    bitboard occ = occupied(b) ^ bb(from);
    int captured = b.squares[to] == no_piece ? 0 : piece_values[type_of(b.squares[to])];
    if (flag_of(m) == en_passant)
    {
        captured = piece_values[pawn];
        occ ^= bb(ep_victim(b.side, to));
    }

    // best case, nothing takes back
    int swing = captured - threshold;
    if (swing < 0)
    {
        return false;
    }

    // nothing of theirs hits the square, or could once the piece leaves
    if (!(theirs.all & bb(to)) && !(theirs.sliders & bb(from)) && flag_of(m) != en_passant)
    {
        return true;
    }

    // worst case, the piece is lost for nothing
    int on_square = is_promotion(m) ? promo_type(m) : type_of(b.squares[from]);
    swing = piece_values[on_square] - swing;
    if (swing <= 0)
    {
        return true;
    }

    // swing is how short the side that just took is if that piece gets taken for free. we want threshold,
    // they want us under it
    bitboard bishops = b.pieces[bishop] | b.pieces[queen];
    bitboard rooks = b.pieces[rook] | b.pieces[queen];
    bitboard attackers = attackers_to(b, to, occ) & occ;
    int us = b.side;
    int side = us ^ 1;

    for (int depth = 0; depth < 31; depth++)
    {
        bitboard mine = attackers & b.colors[side];
        if (!mine)
        {
            break;
        }

        // cheapest attacker goes first
        int type = pawn;
        while (!(mine & b.pieces[type]))
        {
            type++;
        }

        // the king can only take if nothing can take it back
        if (type == king && (attackers & b.colors[side ^ 1]))
        {
            break;
        }

        swing = piece_values[type] - swing;

        // still not short, nothing after this changes it
        if (side == us && swing <= 0)
        {
            return true;
        }
        if (side != us && swing < 0)
        {
            return false;
        }

        // a piece that left a line to the square may have had another one behind it
        occ ^= bb(lsb(mine & b.pieces[type]));
        if (type == pawn || type == bishop || type == queen || type == king)
        {
            attackers |= bishop_attacks(to, occ) & bishops;
        }
        if (type == rook || type == queen || type == king)
        {
            attackers |= rook_attacks(to, occ) & rooks;
        }
        attackers &= occ;
        side ^= 1;
    }

    // nothing left to take with, answer stands
    return side != us;
}
