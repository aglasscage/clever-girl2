#pragma once

#include <string>

#include "bitboard.h"
#include "move.h"
#include "zobrist.h"

enum
{
    white_kingside = 1,
    white_queenside = 2,
    black_kingside = 4,
    black_queenside = 8
};

inline const std::string start_fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";

struct board
{
    bitboard pieces[6];
    bitboard colors[2];

    // uint8_t keeps the board small since we copy it every move
    uint8_t squares[64];

    int side;
    int castling;
    int ep;
    int halfmove;
    int fullmove;
    uint64_t key;

    // only the pawns, for tables keyed by pawn structure
    uint64_t pawn_key;
};

inline bitboard occupied(const board& b)
{
    return b.colors[white] | b.colors[black];
}

inline bitboard piece_bb(const board& b, int color, int type)
{
    return b.pieces[type] & b.colors[color];
}

inline void put_piece(board& b, int piece, int sq)
{
    b.pieces[type_of(piece)] |= bb(sq);
    b.colors[color_of(piece)] |= bb(sq);
    b.squares[sq] = piece;
    b.key ^= zobrist.pieces[piece][sq];
    if (type_of(piece) == pawn)
    {
        b.pawn_key ^= zobrist.pieces[piece][sq];
    }
}

inline void remove_piece(board& b, int sq)
{
    int piece = b.squares[sq];
    b.pieces[type_of(piece)] ^= bb(sq);
    b.colors[color_of(piece)] ^= bb(sq);
    b.squares[sq] = no_piece;
    b.key ^= zobrist.pieces[piece][sq];
    if (type_of(piece) == pawn)
    {
        b.pawn_key ^= zobrist.pieces[piece][sq];
    }
}

inline void move_piece(board& b, int from, int to)
{
    int piece = b.squares[from];
    remove_piece(b, from);
    put_piece(b, piece, to);
}

// the pawn taken en passant sits behind the square the capturing pawn moves to
constexpr int ep_victim(int us, int to)
{
    return us == white ? to - 8 : to + 8;
}

void make_move(board& b, move m);

// pass the turn, only used by null move pruning in search
void make_null_move(board& b);

board from_fen(const std::string& fen);
std::string to_fen(const board& b);
void print_board(const board& b);
