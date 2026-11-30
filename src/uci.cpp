#include <algorithm>
#include <cctype>
#include <chrono>
#include <iostream>
#include <mutex>
#include <pthread.h>
#include <sstream>
#include <string>
#include <tuple>
#include <vector>

#include "bench.h"
#include "movegen.h"
#include "perft.h"
#include "search.h"
#include "syzygy.h"
#include "tt.h"
#include "uci.h"

namespace
{

board b;

constexpr int default_hash_mb = 256;
int hash_mb = default_hash_mb;

// every position of the game so far, the search needs these to spot repetitions
std::vector<uint64_t> keys;

// a pthread and not std::thread so we can pick the stack size. the search recurses up to max_ply
// deep with singular searches on top, more than the 512k macos gives a thread (long checking
// lines in KQK overflowed it)
pthread_t search_thread;
bool searching = false;
std::mutex output_mutex;

struct search_job
{
    board b;
    std::vector<uint64_t> keys;
    search_limits limits;
};

void* run_search(void* arg)
{
    search_job* job = static_cast<search_job*>(arg);
    search(job->b, job->keys, job->limits);
    delete job;
    return nullptr;
}

void stop_search()
{
    stop_requested = true;
    if (searching)
    {
        pthread_join(search_thread, nullptr);
        searching = false;
    }
}

// false for a fen the search could crash on: bad text, not one king a side, pawns on the back ranks,
// more pieces than a game can have, the side not to move in check. castling and ep that don't fit
// the pieces are dropped, a legal fen comes through as it was
bool clean_fen(std::string& fen)
{
    std::istringstream in(fen);
    std::string placement, side, castling = "-", ep = "-", halfmove = "0", fullmove = "1";
    in >> placement >> side >> castling >> ep >> halfmove >> fullmove;

    // a8 first, the way the fen is written
    std::string squares;
    int rows = 1;
    int width = 0;
    for (char c : placement)
    {
        if (c == '/')
        {
            if (width != 8)
            {
                return false;
            }
            rows++;
            width = 0;
            continue;
        }
        if (c >= '1' && c <= '8')
        {
            squares.append(c - '0', '.');
            width += c - '0';
        }
        else if (std::string_view("PNBRQKpnbrqk").find(c) != std::string_view::npos)
        {
            squares += c;
            width++;
        }
        else
        {
            return false;
        }
        if (width > 8)
        {
            return false;
        }
    }
    if (rows != 8 || width != 8 || (side != "w" && side != "b"))
    {
        return false;
    }
    auto at = [&](int sq) { return squares[8 * (7 - sq / 8) + sq % 8]; };
    auto count = [&](char c) { return int(std::count(squares.begin(), squares.end(), c)); };

    if (count('K') != 1 || count('k') != 1)
    {
        return false;
    }
    if (squares.substr(0, 8).find_first_of("Pp") != std::string::npos || squares.substr(56).find_first_of("Pp") != std::string::npos)
    {
        return false;
    }
    // promoted pieces come out of the pawns
    for (std::string side_pieces : {"PNBRQ", "pnbrq"})
    {
        int extra = std::max(0, count(side_pieces[1]) - 2) + std::max(0, count(side_pieces[2]) - 2) + std::max(0, count(side_pieces[3]) - 2) + std::max(0, count(side_pieces[4]) - 1);
        if (count(side_pieces[0]) + extra > 8)
        {
            return false;
        }
    }

    for (char c : halfmove + fullmove)
    {
        if (!std::isdigit(static_cast<unsigned char>(c)))
        {
            return false;
        }
    }
    if (halfmove.size() > 4 || fullmove.size() > 4)
    {
        return false;
    }

    // a right stays only with the king and that rook still at home
    std::string rights;
    for (auto [right, king_sq, rook_sq] : {std::tuple{'K', e1, h1}, std::tuple{'Q', e1, a1}, std::tuple{'k', e8, h8}, std::tuple{'q', e8, a8}})
    {
        bool w = right == 'K' || right == 'Q';
        if (castling.find(right) != std::string::npos && at(king_sq) == (w ? 'K' : 'k') && at(rook_sq) == (w ? 'R' : 'r'))
        {
            rights += right;
        }
    }

    // ep only right behind a pawn that just went two squares
    if (ep.size() != 2 || ep[0] < 'a' || ep[0] > 'h' || ep[1] != (side == "w" ? '6' : '3'))
    {
        ep = "-";
    }
    else
    {
        int sq = parse_square(ep);
        int dir = side == "w" ? -8 : 8;
        if (at(sq) != '.' || at(sq - dir) != '.' || at(sq + dir) != (side == "w" ? 'p' : 'P'))
        {
            ep = "-";
        }
    }

    fen = placement + " " + side + " " + (rights.empty() ? "-" : rights) + " " + ep + " " + halfmove + " " + fullmove;

    // the side to move could take the king
    board next = from_fen(fen);
    next.side ^= 1;
    return !in_check(next);
}

bool set_position(std::string fen)
{
    if (!clean_fen(fen))
    {
        send("info string bad fen, position not changed");
        return false;
    }
    b = from_fen(fen);
    keys.clear();
    keys.push_back(b.key);
    return true;
}

// match the move text against the legal moves so the flags come out right
move parse_move(const std::string& text)
{
    move_list list;
    generate_moves(b, list);
    for (move m : list)
    {
        if (move_to_uci(m) == text)
        {
            return m;
        }
    }
    return no_move;
}

// position startpos moves e2e4 e7e5
// position fen <fen> moves e2e4 e7e5
void parse_position(std::istringstream& in)
{
    std::string token;
    std::string fen;
    in >> token;

    if (token == "startpos")
    {
        fen = start_fen;
        in >> token;
    }
    else
    {
        while (in >> token && token != "moves")
        {
            fen += token + " ";
        }
    }

    if (!set_position(fen))
    {
        return;
    }
    while (in >> token)
    {
        move m = parse_move(token);
        if (m == no_move)
        {
            break;
        }
        make_move(b, m);
        keys.push_back(b.key);
    }
}

// perft with the count for each root move, handy for comparing with other engines
void go_perft(int depth)
{
    auto start = std::chrono::steady_clock::now();

    move_list list;
    generate_moves(b, list);

    uint64_t total = 0;
    for (move m : list)
    {
        board next = b;
        make_move(next, m);
        uint64_t nodes = perft(next, depth - 1);
        total += nodes;
        std::cout << move_to_uci(m) << ": " << nodes << "\n";
    }

    double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    std::cout << "\nnodes " << total << " time " << int(seconds * 1000) << "ms nps " << uint64_t(total / seconds) << std::endl;
}

void go(std::istringstream& in)
{
    search_limits limits;
    std::string token;
    while (in >> token)
    {
        if (token == "perft")
        {
            int depth = 0;
            in >> depth;
            if (depth > 0)
            {
                go_perft(depth);
            }
            return;
        }
        else if (token == "wtime")
        {
            in >> limits.time[white];
            limits.has_clock = true;
        }
        else if (token == "btime")
        {
            in >> limits.time[black];
            limits.has_clock = true;
        }
        else if (token == "winc")
        {
            in >> limits.inc[white];
        }
        else if (token == "binc")
        {
            in >> limits.inc[black];
        }
        else if (token == "movestogo")
        {
            in >> limits.movestogo;
        }
        else if (token == "movetime")
        {
            in >> limits.movetime;
        }
        else if (token == "depth")
        {
            in >> limits.depth;
        }
        else if (token == "nodes")
        {
            in >> limits.nodes;
        }
        else if (token == "infinite")
        {
            limits.infinite = true;
        }
    }

    stop_requested = false;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 64 << 20);
    search_job* job = new search_job{b, keys, limits};
    if (pthread_create(&search_thread, &attr, run_search, job) == 0)
    {
        searching = true;
    }
    else
    {
        // no thread to be had, search on this one so the gui still gets its move
        run_search(job);
    }
    pthread_attr_destroy(&attr);
}

// setoption name Hash value 64
void set_option(std::istringstream& in)
{
    // names can have spaces in them (Move Overhead), everything up to "value"
    std::string token;
    std::string name;
    int value = 0;
    in >> token;
    while (in >> token && token != "value")
    {
        name += (name.empty() ? "" : " ") + token;
    }
    std::string rest;
    std::getline(in, rest);
    if (!rest.empty() && rest[0] == ' ')
    {
        rest.erase(0, 1);
    }
    // some windows guis end lines with \r\n, and the \r would stay on the end of a path
    while (!rest.empty() && std::isspace(static_cast<unsigned char>(rest.back())))
    {
        rest.pop_back();
    }
    try
    {
        value = std::stoi(rest);
    }
    catch (...)
    {
        value = 0;
    }

    if (name == "Hash" && value > 0)
    {
        hash_mb = value;
        tt_resize(hash_mb);
    }
    if (name == "Threads")
    {
        set_threads(value);
    }
    if (name == "Move Overhead")
    {
        move_overhead = std::clamp(value, 0, 5000);
    }
    if (name == "SyzygyPath")
    {
        int n = syzygy_init(rest.c_str());
        send("info string syzygy " + std::to_string(n) + " piece tables");
    }
}

}

void uci_loop()
{
    tt_resize(hash_mb);
    set_position(start_fen);

    std::string line;
    while (std::getline(std::cin, line))
    {
        std::istringstream in(line);
        std::string command;
        in >> command;

        if (command == "uci")
        {
            send("id name Clever Girl 2.0");
            send("id author Seth Kasmann");
            send("option name Hash type spin default " + std::to_string(default_hash_mb) + " min 1 max 4096");
            send("option name Threads type spin default 1 min 1 max 256");
            send("option name Move Overhead type spin default 10 min 0 max 5000");
            send("option name SyzygyPath type string default <empty>");
            send("uciok");
        }
        else if (command == "isready")
        {
            send("readyok");
        }
        else if (command == "setoption")
        {
            stop_search();
            set_option(in);
        }
        else if (command == "ucinewgame")
        {
            stop_search();
            clear_search();
            set_position(start_fen);
        }
        else if (command == "position")
        {
            stop_search();
            parse_position(in);
        }
        else if (command == "go")
        {
            stop_search();
            go(in);
        }
        else if (command == "stop")
        {
            stop_search();
        }
        else if (command == "d")
        {
            print_board(b);
        }
        else if (command == "bench")
        {
            stop_search();
            bench();
            tt_resize(hash_mb);
        }
        else if (command == "quit")
        {
            break;
        }
    }

    stop_search();
}

void send(const std::string& line)
{
    std::lock_guard<std::mutex> lock(output_mutex);
    std::cout << line << std::endl;
}
