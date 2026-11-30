#include <cstdlib>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

#include "datagen.h"
#include "movegen.h"
#include "nnue.h"
#include "prng.h"
#include "search.h"

namespace
{

constexpr int random_plies = 8;
constexpr uint64_t nodes_per_move = 5000;
constexpr int max_plies = 400;

// a side is called the winner once the score stays past this for a while
constexpr int win_score = 2000;
constexpr int win_plies = 6;

// long dead equal games are called a draw
constexpr int draw_after = 80;
constexpr int draw_score = 10;
constexpr int draw_plies = 10;

struct position
{
    std::string fen;
    int score;
    int eval;
};

struct packed_position
{
    uint64_t occupied;
    uint8_t pieces[16];
    int16_t score;
    int16_t eval;
    uint8_t result;
    uint8_t side;
    int16_t unused;
};

static_assert(sizeof(packed_position) == 32);

bool insufficient_material(const board& b)
{
    if (b.pieces[pawn] | b.pieces[rook] | b.pieces[queen])
    {
        return false;
    }
    return popcount(b.pieces[knight] | b.pieces[bishop]) <= 1;
}

// three times the same position, only looking back as far as the last pawn move or capture
bool threefold(const board& b, const std::vector<uint64_t>& keys)
{
    int count = 0;
    int last = int(keys.size()) - 1;
    for (int i = last; i >= 0 && i >= last - b.halfmove; i -= 2)
    {
        if (keys[i] == b.key)
        {
            count++;
        }
    }
    return count >= 3;
}

bool is_noisy(const board& b, move m)
{
    return b.squares[to_sq(m)] != no_piece || flag_of(m) == en_passant || is_promotion(m);
}

// plays one game, returns the result from white's point of view or -1 if the opening was no good
double play_game(prng& rng, std::vector<position>& positions, uint64_t soft_nodes)
{
    board b = from_fen(start_fen);
    std::vector<uint64_t> keys = {b.key};

    for (int i = 0; i < random_plies; i++)
    {
        move_list list;
        generate_moves(b, list);
        if (list.size == 0)
        {
            return -1;
        }
        make_move(b, list.moves[rng.next() % list.size]);
        keys.push_back(b.key);
    }

    // with a soft limit every search finishes the iteration it's on, the hard limit is only a backstop
    search_limits limits;
    limits.nodes = soft_nodes > 0 ? 8 * soft_nodes : nodes_per_move;
    limits.soft_nodes = soft_nodes;
    limits.silent = true;

    clear_search();

    // random moves can leave one side way ahead, those games don't teach much
    if (std::abs(search(b, keys, limits).score) > 1000)
    {
        return -1;
    }

    int winning_plies = 0;
    int drawn_plies = 0;

    for (int ply = 0; ply < max_plies; ply++)
    {
        move_list list;
        generate_moves(b, list);
        if (list.size == 0)
        {
            if (!in_check(b))
            {
                return 0.5;
            }
            return b.side == white ? 0.0 : 1.0;
        }

        if (b.halfmove >= 100 || threefold(b, keys) || insufficient_material(b))
        {
            return 0.5;
        }

        search_result r = search(b, keys, limits);
        int white_score = b.side == white ? r.score : -r.score;

        // only quiet positions with a normal score are any use for training an eval
        if (!in_check(b) && !is_noisy(b, r.best) && std::abs(r.score) < win_score)
        {
            accumulator acc;
            refresh(acc, b);
            int eval = nnue_evaluate(acc, b);
            positions.push_back({to_fen(b), white_score, b.side == white ? eval : -eval});
        }

        winning_plies = std::abs(white_score) >= win_score ? winning_plies + 1 : 0;
        if (winning_plies >= win_plies)
        {
            return white_score > 0 ? 1.0 : 0.0;
        }

        drawn_plies = ply >= draw_after && std::abs(white_score) <= draw_score ? drawn_plies + 1 : 0;
        if (drawn_plies >= draw_plies)
        {
            return 0.5;
        }

        make_move(b, r.best);
        keys.push_back(b.key);
    }
    return 0.5;
}

}

void datagen(const std::string& file, int games, uint64_t seed, uint64_t soft_nodes)
{
    std::ofstream out(file, std::ios::app);
    prng rng{seed * 2654435761ULL + 1};
    stop_requested = false;

    long total_positions = 0;
    int played = 0;
    while (played < games)
    {
        std::vector<position> positions;
        double result = play_game(rng, positions, soft_nodes);
        if (result < 0)
        {
            continue;
        }

        for (const position& p : positions)
        {
            out << p.fen << " | " << p.score << " | " << result << " | " << p.eval << "\n";
        }
        out.flush();

        played++;
        total_positions += positions.size();
        if (played % 100 == 0)
        {
            std::cout << played << " games " << total_positions << " positions" << std::endl;
        }
    }
}

void convert(const std::string& in_file, const std::string& out_file)
{
    std::ifstream in(in_file);
    std::ofstream out(out_file, std::ios::binary);

    long count = 0;
    std::string line;
    while (std::getline(in, line))
    {
        // fen | score | result | eval. older data has one more column, stoi stops at the space before it
        size_t a = line.find(" | ");
        size_t b = line.find(" | ", a + 3);
        size_t c = line.find(" | ", b + 3);
        if (a == std::string::npos || b == std::string::npos || c == std::string::npos)
        {
            continue;
        }

        board pos = from_fen(line.substr(0, a));
        double result = std::stod(line.substr(b + 3, c - b - 3));

        packed_position p{};
        p.occupied = occupied(pos);
        p.score = std::stoi(line.substr(a + 3, b - a - 3));
        p.eval = std::stoi(line.substr(c + 3));
        p.result = 1;
        if (result > 0.75)
        {
            p.result = 2;
        }
        else if (result < 0.25)
        {
            p.result = 0;
        }
        p.side = pos.side;

        bitboard occ = p.occupied;
        int k = 0;
        while (occ)
        {
            int sq = pop_lsb(occ);
            p.pieces[k / 2] |= pos.squares[sq] << (4 * (k % 2));
            k++;
        }

        out.write(reinterpret_cast<const char*>(&p), sizeof(p));
        count++;
    }
    std::cout << count << " positions" << std::endl;
}
