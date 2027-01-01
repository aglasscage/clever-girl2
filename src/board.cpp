#include <iostream>
#include <sstream>

#include "board.h"

namespace
{

constexpr std::string_view piece_chars = "PNBRQKpnbrqk";
constexpr std::string_view castling_chars = "KQkq";

// castling rights lost when anything moves from or to each square
constexpr std::array<int, 64> castling_lost_table()
{
    std::array<int, 64> lost{};
    lost[e1] = white_kingside | white_queenside;
    lost[h1] = white_kingside;
    lost[a1] = white_queenside;
    lost[e8] = black_kingside | black_queenside;
    lost[h8] = black_kingside;
    lost[a8] = black_queenside;
    return lost;
}

constexpr std::array<int, 64> castling_lost = castling_lost_table();

}

void make_move(board& b, move m)
{
    int us = b.side;
    int them = us ^ 1;
    int from = from_sq(m);
    int to = to_sq(m);
    int flag = flag_of(m);

    // no branches here, they mispredict too much. taking nothing looks like a pawn that isn't there
    int piece = b.squares[from];
    int taken = b.squares[to];
    int type = type_of(piece);
    int taken_type = type_of(taken);
    uint64_t moved_key = zobrist.pieces[piece][from] ^ zobrist.pieces[piece][to];
    uint64_t taken_key = zobrist.pieces[taken][to];
    b.pieces[taken_type] &= ~bb(to);
    b.colors[them] &= ~bb(to);
    b.pieces[type] ^= bb(from) | bb(to);
    b.colors[us] ^= bb(from) | bb(to);
    b.squares[from] = no_piece;
    b.squares[to] = piece;
    b.key ^= moved_key ^ taken_key ^ zobrist.side;
    b.pawn_key ^= (type == pawn ? moved_key : 0) ^ (taken_type == pawn ? taken_key : 0);
    b.halfmove = type == pawn || taken != no_piece ? 0 : b.halfmove + 1;
    b.fullmove += us;
    b.side = them;

    if (b.ep != no_square)
    {
        b.key ^= zobrist.ep_file[file_of(b.ep)];
        b.ep = no_square;
    }

    if (flag == double_push)
    {
        // same rule as from_fen, only set ep if a pawn can take
        int ep = (from + to) / 2;
        if (pawn_attacks[us][ep] & piece_bb(b, them, pawn))
        {
            b.ep = ep;
            b.key ^= zobrist.ep_file[file_of(ep)];
        }
    }
    else if (flag == en_passant)
    {
        remove_piece(b, ep_victim(us, to));
    }
    else if (flag == castle)
    {
        // king already moved so move the rook too, h to f or a to d
        if (to > from)
        {
            move_piece(b, to + 1, to - 1);
        }
        else
        {
            move_piece(b, to - 2, to + 1);
        }
    }
    else if (is_promotion(m))
    {
        remove_piece(b, to);
        put_piece(b, make_piece(us, promo_type(m)), to);
    }

    int castling = b.castling & ~castling_lost[from] & ~castling_lost[to];
    b.key ^= zobrist.castling[b.castling] ^ zobrist.castling[castling];
    b.castling = castling;
}

void make_null_move(board& b)
{
    if (b.ep != no_square)
    {
        b.key ^= zobrist.ep_file[file_of(b.ep)];
        b.ep = no_square;
    }

    // not a real move so repetitions can't reach back past it
    b.halfmove = 0;

    b.side ^= 1;
    b.key ^= zobrist.side;
}

board from_fen(const std::string& fen)
{
    board b{};
    for (int sq = 0; sq < 64; sq++)
    {
        b.squares[sq] = no_piece;
    }

    // some fens leave off the clocks so start with defaults
    std::string placement;
    std::string side;
    std::string castling;
    std::string ep;
    std::string halfmove = "0";
    std::string fullmove = "1";

    std::istringstream in(fen);
    in >> placement >> side >> castling >> ep >> halfmove >> fullmove;

    b.halfmove = std::stoi(halfmove);
    b.fullmove = std::stoi(fullmove);

    int sq = a8;
    for (char c : placement)
    {
        if (c == '/')
        {
            sq -= 16;
        }
        else if (c >= '1' && c <= '8')
        {
            sq += c - '0';
        }
        else
        {
            put_piece(b, piece_chars.find(c), sq);
            sq++;
        }
    }

    b.side = side == "w" ? white : black;
    if (b.side == black)
    {
        b.key ^= zobrist.side;
    }

    for (char c : castling)
    {
        if (c != '-')
        {
            b.castling |= 1 << castling_chars.find(c);
        }
    }
    b.key ^= zobrist.castling[b.castling];

    // only keep ep if a pawn can actually take so the same position always gets the same key
    b.ep = no_square;
    if (ep != "-")
    {
        int ep_sq = parse_square(ep);
        if (pawn_attacks[b.side ^ 1][ep_sq] & piece_bb(b, b.side, pawn))
        {
            b.ep = ep_sq;
            b.key ^= zobrist.ep_file[file_of(ep_sq)];
        }
    }

    return b;
}

std::string to_fen(const board& b)
{
    std::string fen;
    for (int rank = 7; rank >= 0; rank--)
    {
        int empty = 0;
        for (int file = 0; file < 8; file++)
        {
            int piece = b.squares[8 * rank + file];
            if (piece == no_piece)
            {
                empty++;
                continue;
            }
            if (empty > 0)
            {
                fen += char('0' + empty);
                empty = 0;
            }
            fen += piece_chars[piece];
        }
        if (empty > 0)
        {
            fen += char('0' + empty);
        }
        if (rank > 0)
        {
            fen += '/';
        }
    }

    fen += b.side == white ? " w " : " b ";

    std::string castling;
    for (int i = 0; i < 4; i++)
    {
        if (b.castling & (1 << i))
        {
            castling += castling_chars[i];
        }
    }
    fen += castling.empty() ? "-" : castling;

    fen += " ";
    fen += b.ep == no_square ? "-" : square_name(b.ep);
    fen += " " + std::to_string(b.halfmove) + " " + std::to_string(b.fullmove);
    return fen;
}

void print_board(const board& b)
{
    for (int rank = 7; rank >= 0; rank--)
    {
        std::cout << rank + 1 << " ";
        for (int file = 0; file < 8; file++)
        {
            int piece = b.squares[8 * rank + file];
            std::cout << " " << (piece == no_piece ? '.' : piece_chars[piece]);
        }
        std::cout << "\n";
    }
    std::cout << "\n   a b c d e f g h\n\n";
    std::cout << "fen: " << to_fen(b) << "\n";
    std::cout << "key: " << std::hex << b.key << std::dec << "\n";
}
