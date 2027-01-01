#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <pthread.h>
#include <sstream>
#include <string>
#include <thread>

#include "eval.h"
#include "memory.h"
#include "movegen.h"
#include "nnue.h"
#include "search.h"
#include "see.h"
#include "syzygy.h"
#include "tt.h"
#include "uci.h"

namespace
{

constexpr int infinity = 32001;
constexpr int mate_score = 32000;
constexpr int max_ply = 128;

// how much of the game before the root a search keeps for spotting repetitions. one can't reach
// back past the last capture or pawn move, 100 plies at most
constexpr int max_game_keys = 512;

// scores past this are mates, the distance to mate is the difference from mate_score
constexpr int mate_bound = mate_score - max_ply;

// slots in each eval correction table
constexpr int correction_size = 16384;

// pawn structures the pawn history tells apart
constexpr int pawn_history_size = 1024;

// continuation history looks at the moves this many plies back
constexpr int cont_plies[3] = {1, 2, 4};

std::chrono::steady_clock::time_point start_time;
int soft_limit;
int hard_limit;
uint64_t node_limit;

// what the search learns about moves and evals. all threads share one set without locks, an update
// lost now and then doesn't matter
struct learned_tables
{
    // how often each quiet move caused a cutoff, by side, from and to
    int16_t history[2][64][64];

    // same idea for a quiet move played right after another move:
    // [previous piece][previous to][piece][to], used for the moves one and two plies back
    int16_t cont_history[12][64][12][64];

    // how often each capture caused a cutoff, by moving piece, to square and captured type
    int16_t capture_history[12][64][6];

    // quiet history again but keyed by the pawn structure, a plan that works with these pawns
    int16_t pawn_history[pawn_history_size][12][64];

    // how far off the static eval has been for each pawn structure, by side to move.
    // stored times 16 for some extra precision
    int16_t correction[2][correction_size];

    // the same for where each color's other pieces stand, by side to move, color and a hash of the pieces
    int16_t piece_correction[2][2][correction_size];

    // and for the last two moves together: [side][piece and to one ply back][piece and to two plies back]
    int16_t pair_correction[2][768][768];

    // the quiet move that refuted each opponent move last time, by its piece and to square
    move counter_move[12][64];
};
learned_tables* learned;

// everything else a search thread changes as it goes, one set per thread (the Threads option). each
// searching thread reaches its own set through td
struct thread_data
{
    uint64_t nodes;
    bool stopped;

    // the depth a helper is searching
    int root_depth;

    // nodes spent under each root move this search, by from and to square
    uint64_t root_nodes[64][64];

    // the key of every position on the way here, the game's first and then the line being searched
    uint64_t keys[max_game_keys + max_ply];
    int key_count;

    // the net's first layer at each ply, children are updated from their parent
    accumulator acc_stack[max_ply + 1];

    // did the net run at each ply, and evals done ahead of time
    bool net_ran[max_ply + 1];
    int early_eval[max_ply + 1];

    // the piece moved and where it went at each ply, for continuation history.
    // no_piece after a null move
    int stack_piece[max_ply];
    int stack_to[max_ply];
    int stack_from[max_ply];

    // the last quiet move that caused a cutoff at each ply
    move killers[max_ply];

    // static eval at each ply, to see if things are getting better for the side to move
    int eval_stack[max_ply];

    // double extensions used on the way to each ply, capped so they can't blow up the search
    int double_extensions[max_ply];

    // beta cutoffs seen so far in the children of the node one ply up
    int cutoffs[max_ply + 2];

    move pv[max_ply][max_ply];
    int pv_length[max_ply];
};

// alloc_table hands these out zeroed, which is where every table in it starts
std::vector<thread_data*> pool;
thread_local thread_data* td = nullptr;
// set by the main search thread when it's done, the helpers stop on it
std::atomic<bool> stop_all = false;
// the last depth the main thread finished. a helper still on it or below gives up and moves on,
// what it found so far is in the hash table anyway
std::atomic<int> main_done = 0;

// what the net said about the positions evaluated lately: the top 48 bits of the key with the eval
// in the low 16. every thread reads and writes it without locks, an entry is a single 8 byte store.
// a position's eval never changes, so it is never cleared
constexpr int eval_cache_size = 1 << 22;
uint64_t* eval_cache;

// the keys of late moves' positions that some thread is searching right now
std::atomic<uint64_t> busy[4096];

// how much to reduce a late quiet move, by depth and move number, in 1024ths of a ply
int reductions[64][64];

// a piece attacked by something cheaper should move, and shouldn't move to where it is attacked.
// walking into an attack is the rarer good move of the two, so it costs more than escaping gains
constexpr int threat_escape = 8250;
constexpr int threat_enter = 16876;
constexpr int attack_bonus = 4125;

// the root moves that hold a tablebase draw, empty when the root isn't one
move_list root_keep;

int elapsed_ms()
{
    auto now = std::chrono::steady_clock::now();
    return std::chrono::duration_cast<std::chrono::milliseconds>(now - start_time).count();
}

// soft limit: don't start another iteration, hard limit: stop right away
void set_time_limits(int side, int move_number, const search_limits& limits)
{
    soft_limit = 0;
    hard_limit = 0;

    if (limits.movetime > 0)
    {
        // the gui's lag comes out of this too, same as with a clock
        soft_limit = std::max(limits.movetime - move_overhead, 1);
        hard_limit = soft_limit;
    }
    else if (limits.has_clock)
    {
        // guis can send 0 or less when the clock is about to run out
        int time = std::max(limits.time[side] - move_overhead, 1);
        int moves_left = limits.movestogo > 0 ? limits.movestogo : 19;
        int share = 4 * moves_left;
        if (limits.movestogo == 0)
        {
            // a flatter clock: a smaller share of it per move before move 18, a larger one after.
            // 1/21 at move 9, 1/19 at move 18, 1/17.5 from move 24 on
            share += std::clamp(18 - move_number, -6, 8);
        }
        // most of the increment goes into the move. with half of it our clock sat near 9 s through
        // the second half of 60+0.6 games while the opponents' ran down to about 4
        soft_limit = int(int64_t(time) * 4 / share) + limits.inc[side] * 85 / 100;
        hard_limit = std::min(soft_limit * 4, time / 2);
        soft_limit = std::min(soft_limit, hard_limit);

        // 0 means no limit so never round down to it
        soft_limit = std::max(soft_limit, 1);
        hard_limit = std::max(hard_limit, 1);
    }
}

void check_time()
{
    if ((td->nodes & 1023) != 0)
    {
        return;
    }
    // only the main thread watches the clock and the node limit, the helpers stop when it does
    if (td != pool[0])
    {
        td->stopped = stop_all.load(std::memory_order_relaxed) || main_done.load(std::memory_order_relaxed) >= td->root_depth;
        return;
    }
    if (stop_requested || (hard_limit > 0 && elapsed_ms() >= hard_limit) || (node_limit > 0 && td->nodes >= node_limit))
    {
        td->stopped = true;
    }
}

// upcoming repetition: a reversible move between two squares always changes the key by the same amount,
// so those moves go in a small cuckoo table looked up by key difference
constexpr int cuckoo_size = 8192;
uint64_t cuckoo_keys[cuckoo_size];
move cuckoo_moves[cuckoo_size];

void init_cuckoo()
{
    // start empty, filling it a second time would put each move in twice and a third time never
    // finishes
    std::memset(cuckoo_keys, 0, sizeof(cuckoo_keys));
    std::memset(cuckoo_moves, 0, sizeof(cuckoo_moves));
    for (int piece = 0; piece < 12; piece++)
    {
        int type = type_of(piece);
        if (type == pawn)
        {
            continue;
        }
        for (int from = 0; from < 64; from++)
        {
            for (int to = from + 1; to < 64; to++)
            {
                if (!(piece_attacks(type, from, 0) & bb(to)))
                {
                    continue;
                }
                uint64_t key = zobrist.pieces[piece][from] ^ zobrist.pieces[piece][to] ^ zobrist.side;
                move m = encode_move(from, to, normal);
                int slot = key & (cuckoo_size - 1);
                while (true)
                {
                    std::swap(cuckoo_keys[slot], key);
                    std::swap(cuckoo_moves[slot], m);
                    if (m == no_move)
                    {
                        break;
                    }
                    // the one pushed out goes to its other slot
                    int first = key & (cuckoo_size - 1);
                    slot = slot == first ? int((key >> 16) & (cuckoo_size - 1)) : first;
                }
            }
        }
    }
}

// can the side to move play one move that brings back a position from earlier in this search
bool upcoming_repetition(const board& b, int ply)
{
    int last = td->key_count - 1;
    bitboard occ = occupied(b);
    for (int i = 3; i <= b.halfmove && i < ply && i <= last; i += 2)
    {
        uint64_t diff = b.key ^ td->keys[last - i];
        int slot = diff & (cuckoo_size - 1);
        if (cuckoo_keys[slot] != diff)
        {
            slot = (diff >> 16) & (cuckoo_size - 1);
            if (cuckoo_keys[slot] != diff)
            {
                continue;
            }
        }
        int from = from_sq(cuckoo_moves[slot]);
        int to = to_sq(cuckoo_moves[slot]);
        if (between_bb[from][to] & occ)
        {
            continue;
        }
        int sq = b.squares[from] != no_piece ? from : to;
        if (color_of(b.squares[sq]) == b.side)
        {
            return true;
        }
    }
    return false;
}

// keys ends with the current position. repeats are an even number of plies back, never past the last
// pawn move or capture. in the search one repeat is a draw, before the root it takes two
bool is_repetition(const board& b, int ply)
{
    int last = td->key_count - 1;
    int seen = 0;
    for (int i = last - 2; i >= 0 && i >= last - b.halfmove; i -= 2)
    {
        if (td->keys[i] == b.key)
        {
            if (last - i < ply)
            {
                return true;
            }
            seen++;
            if (seen == 2)
            {
                return true;
            }
        }
    }
    return false;
}

// a tablebase win or loss scores well above any eval but below mate, so the search still finds
// the shortest line
int tb_score(int wdl, int ply)
{
    if (wdl == tb_win)
    {
        return mate_bound - max_ply - ply;
    }
    if (wdl == tb_loss)
    {
        return -mate_bound + max_ply + ply;
    }
    return 0;
}

// mate scores are stored as distance from this node, not from the root
int score_to_tt(int score, int ply)
{
    if (score >= mate_bound)
    {
        return score + ply;
    }
    if (score <= -mate_bound)
    {
        return score - ply;
    }
    return score;
}

int score_from_tt(int score, int ply)
{
    if (score >= mate_bound)
    {
        return score - ply;
    }
    if (score <= -mate_bound)
    {
        return score + ply;
    }
    return score;
}

// can a stored bound answer this window on its own
bool tt_cutoff(const tt_entry& entry, int score, int alpha, int beta)
{
    return entry.bound == exact_bound
        || (entry.bound == lower_bound && score >= beta)
        || (entry.bound == upper_bound && score <= alpha);
}

// a searched score beats the eval where its bound says which side it errs on
bool tt_beats_eval(const tt_entry& entry, int score, int eval)
{
    return std::abs(score) < mate_bound && (entry.bound == exact_bound
        || (entry.bound == lower_bound && score > eval)
        || (entry.bound == upper_bound && score < eval));
}

bool is_capture(const board& b, move m)
{
    return b.squares[to_sq(m)] != no_piece || flag_of(m) == en_passant;
}

bool is_quiet(const board& b, move m)
{
    return !is_capture(b, m) && !is_promotion(m);
}

int captured_type(const board& b, move m)
{
    return flag_of(m) == en_passant ? pawn : type_of(b.squares[to_sq(m)]);
}

// pulls h toward +-16384 without ever passing it so old info fades out
void apply_bonus(int16_t& h, int bonus)
{
    h += bonus - h * std::abs(bonus) / 16384;
}

// how much a cutoff at this depth moves the history tables
int history_bonus(int depth)
{
    return std::min(60 * depth * depth + 32 * depth, 1603);
}

void update_quiet(const board& b, move m, int ply, int bonus)
{
    int piece = b.squares[from_sq(m)];
    apply_bonus(learned->history[b.side][from_sq(m)][to_sq(m)], bonus);
    apply_bonus(learned->pawn_history[b.pawn_key % pawn_history_size][piece][to_sq(m)], bonus);
    for (int k = 0; k < 3; k++)
    {
        int p = ply - cont_plies[k];
        if (p >= 0 && td->stack_piece[p] != no_piece)
        {
            apply_bonus(learned->cont_history[td->stack_piece[p]][td->stack_to[p]][piece][to_sq(m)], bonus);
        }
    }
}

void update_capture(const board& b, move m, int bonus)
{
    apply_bonus(learned->capture_history[b.squares[from_sq(m)]][to_sq(m)][captured_type(b, m)], bonus);
}

// a hash of one color's knights, bishops, rooks, queens and king
int piece_key(const board& b, int color)
{
    uint64_t h = 0;
    for (int t = knight; t <= king; t++)
    {
        h = (h ^ (b.colors[color] & b.pieces[t])) * 0x9e3779b97f4a7c15ULL;
        h ^= h >> 29;
    }
    return int(h % correction_size);
}

// the stronger side has no pawns and not enough extra material to mate, call it close to a draw
int material_scale(const board& b, int eval)
{
    int strong = eval > 0 ? b.side : b.side ^ 1;
    if (piece_bb(b, strong, pawn))
    {
        return eval;
    }
    int strong_material = 0;
    int weak_material = 0;
    for (int type = knight; type <= queen; type++)
    {
        strong_material += piece_values[type] * popcount(piece_bb(b, strong, type));
        weak_material += piece_values[type] * popcount(piece_bb(b, strong ^ 1, type));
    }
    bool two_knights_only = strong_material == 600 && popcount(piece_bb(b, strong, knight)) == 2 && weak_material == 0;
    if (strong_material - weak_material < 400 || two_knights_only)
    {
        return eval / 8;
    }
    return eval;
}

// against a bare king push it to the edge and bring ours closer
int mop_up(const board& b)
{
    for (int weak = white; weak <= black; weak++)
    {
        if (b.colors[weak] & ~b.pieces[king])
        {
            continue;
        }
        int strong = weak ^ 1;
        if (!(b.colors[strong] & ~b.pieces[king]))
        {
            return 0;
        }
        int wk = lsb(piece_bb(b, weak, king));
        int sk = lsb(piece_bb(b, strong, king));
        int edge = std::max(std::abs(2 * file_of(wk) - 7), std::abs(2 * rank_of(wk) - 7)) / 2;
        int kings_apart = std::max(std::abs(file_of(wk) - file_of(sk)), std::abs(rank_of(wk) - rank_of(sk)));
        int bonus = 20 * edge + 10 * (7 - kings_apart);
        return strong == b.side ? bonus : -bonus;
    }
    return 0;
}

constexpr int no_eval = 1 << 30;

// a new position's first child is nearly always new too, so run the net while its hash entry loads
void evaluate_ahead(const board& next, int ply, bool first_child, bool checked)
{
    bool now = first_child && td->net_ran[ply] && !checked;
    td->early_eval[ply + 1] = now ? nnue_evaluate(td->acc_stack[ply + 1], next) : no_eval;
}

// cached net eval, about a quarter of evals are positions we've seen before (re-searches, razoring,
// next iteration)
int cached_evaluate(const board& b, int ply)
{
    uint64_t& slot = eval_cache[b.key & (eval_cache_size - 1)];
    int eval = td->early_eval[ply];
    if (eval == no_eval)
    {
        uint64_t seen = slot;
        if ((seen ^ b.key) >> 16 == 0)
        {
            return int16_t(seen);
        }
        eval = nnue_evaluate(td->acc_stack[ply], b);
    }
    td->net_ran[ply] = true;

    // one that doesn't fit in 16 bits just isn't kept
    if (eval == int16_t(eval))
    {
        slot = (b.key & ~0xffffULL) | uint16_t(eval);
    }
    return eval;
}

// starts loading what the child looks up first, so it doesn't wait on memory
void prefetch(uint64_t key)
{
    tt_prefetch(key);
    __builtin_prefetch(&eval_cache[key & (eval_cache_size - 1)]);
}

// static eval plus what the correction tables learned about positions like this one,
// kept clear of mate scores
int corrected_eval(const board& b, int raw_eval, int ply)
{
    int eval = raw_eval + learned->correction[b.side][b.pawn_key % correction_size] * 17 / 512;
    eval += (learned->piece_correction[b.side][white][piece_key(b, white)] + learned->piece_correction[b.side][black][piece_key(b, black)]) * 12 / 512;
    if (ply >= 2 && td->stack_piece[ply - 1] != no_piece && td->stack_piece[ply - 2] != no_piece)
    {
        eval += learned->pair_correction[b.side][td->stack_piece[ply - 1] * 64 + td->stack_to[ply - 1]][td->stack_piece[ply - 2] * 64 + td->stack_to[ply - 2]] * 14 / 512;
    }
    eval += mop_up(b);
    eval = material_scale(b, eval);

    // the closer the fifty move rule the less any advantage is worth
    eval = eval * (214 - std::min(b.halfmove, 100)) / 214;
    return std::clamp(eval, -mate_bound + 1, mate_bound - 1);
}

// move the stored error part of the way toward what this search found, more for deeper searches
void update_correction(const board& b, int raw_eval, int score, int depth, int ply)
{
    int error = std::clamp(score - raw_eval, -400, 400);
    int weight = std::min(depth + 1, 16);

    // the piece tables learn what the pawn table didn't explain
    int pawn_part = raw_eval + learned->correction[b.side][b.pawn_key % correction_size] * 17 / 512;
    int piece_error = std::clamp(score - pawn_part, -400, 400);
    for (int color = white; color <= black; color++)
    {
        int16_t& pc = learned->piece_correction[b.side][color][piece_key(b, color)];
        pc += (piece_error * 16 - pc) * weight / 153;
    }
    if (ply >= 2 && td->stack_piece[ply - 1] != no_piece && td->stack_piece[ply - 2] != no_piece)
    {
        int16_t& pair = learned->pair_correction[b.side][td->stack_piece[ply - 1] * 64 + td->stack_to[ply - 1]][td->stack_piece[ply - 2] * 64 + td->stack_to[ply - 2]];
        pair += (piece_error * 16 - pair) * weight / 153;
    }

    int16_t& c = learned->correction[b.side][b.pawn_key % correction_size];
    c += (error * 16 - c) * weight / 153;
}

// squares a bishop or rook would hit one of these from
bitboard slider_hits(int type, bitboard targets, bitboard occ)
{
    bitboard from = 0;
    while (targets)
    {
        from |= piece_attacks(type, pop_lsb(targets), occ);
    }
    return from;
}

// captures and promotions: most valuable victim first, then what's worked before. captures that lose
// material go after the quiet moves
int score_loud(const board& b, const attack_maps& theirs, move m)
{
    int score = 0;
    bool safe = false;
    if (is_capture(b, m))
    {
        int piece = b.squares[from_sq(m)];
        int taken = captured_type(b, m);
        score += 10 * piece_values[taken];
        score += learned->capture_history[piece][to_sq(m)][taken] / 4;

        // taking something worth at least as much as what takes it can't lose material
        // whatever takes back, so see has nothing to say. about a third of all captures
        int taker = is_promotion(m) ? promo_type(m) : type_of(piece);
        safe = piece_values[taken] >= piece_values[taker];
    }
    if (is_promotion(m))
    {
        score += piece_values[promo_type(m)];
    }
    return safe || see_at_least(b, theirs, m, 0) ? 100000 + score : -100000 + score;
}

constexpr move promo_flags[4] = {promo_queen, promo_knight, promo_rook, promo_bishop};

// 1, 2, 3... compilers are bad at counting in vectors
constexpr std::array<uint16_t, 256 + 16> count_places()
{
    std::array<uint16_t, 256 + 16> places{};
    for (int i = 0; i < 256 + 16; i++)
    {
        places[i] = i + 1;
    }
    return places;
}
constexpr std::array<uint16_t, 256 + 16> places = count_places();

// all captures and promotions with their ordering scores
void make_captures(const board& b, const attack_maps& theirs, move_list& list, int* scores, move tt_move)
{
    move_sets sets;
    find_moves(b, theirs, sets, true);
    for (int k = 0; k < sets.size; k++)
    {
        const move_set& set = sets.sets[k];
        for (bitboard targets = set.to; targets;)
        {
            int to = pop_lsb(targets);
            int from = set.type == pawn ? to - set.from : set.from;
            for (int j = 0; j < (set.flag == promo_queen ? 4 : 1); j++)
            {
                move m = encode_move(from, to, set.flag == promo_queen ? promo_flags[j] : set.flag);
                scores[list.size] = m == tt_move ? 1000000 : score_loud(b, theirs, m);
                list.add(m);
            }
        }
    }

    // make_keys reads whole blocks
    std::fill_n(scores + list.size, 16, 0);
}

// all moves with their ordering scores, higher goes first
void make_moves(const board& b, const attack_maps& attacks, move_list& list, int* scores, move tt_move, int ply)
{
    move_sets sets;
    find_moves(b, attacks, sets, false);

    // the answer that worked the last time the opponent played this
    move counter = no_move;
    if (ply >= 1 && td->stack_piece[ply - 1] != no_piece)
    {
        counter = learned->counter_move[td->stack_piece[ply - 1]][td->stack_to[ply - 1]];
    }

    // a quiet move that refuted a sibling position often refutes this one too
    move killer = td->killers[ply];

    // quiet history rows: from/to, piece/to for these pawns, and moves 1, 2 and 4 plies back
    static constexpr int16_t no_history[12 * 64] = {};
    const int16_t* history_row = learned->history[b.side][0];
    const int16_t* pawn_row = learned->pawn_history[b.pawn_key % pawn_history_size][0];
    const int16_t* cont_rows[3];
    for (int k = 0; k < 3; k++)
    {
        int p = ply - cont_plies[k];
        bool known = p >= 0 && td->stack_piece[p] != no_piece;
        cont_rows[k] = known ? learned->cont_history[td->stack_piece[p]][td->stack_to[p]][0] : no_history;
    }

    // squares where each of our pieces can be hit by something cheaper, pawns count twice
    bitboard by_pawn = attacks.pawns;
    bitboard by_minor = by_pawn | attacks.minors;
    const bitboard cheaper[6] = {0, by_pawn, by_pawn, by_minor, by_minor | attacks.rooks, 0};

    // squares each of our pieces would hit something bigger from
    bitboard theirs = b.colors[b.side ^ 1];
    bitboard occ = occupied(b);
    bitboard big = theirs & (b.pieces[rook] | b.pieces[queen]);
    bitboard queens = theirs & b.pieces[queen];
    bitboard not_pawns = big | (theirs & (b.pieces[knight] | b.pieces[bishop]));
    bitboard hits[6] = {pawn_attack_map(not_pawns, b.side ^ 1), 0, slider_hits(bishop, big, occ), slider_hits(rook, queens, occ), 0, 0};
    for (bitboard targets = big; targets;)
    {
        hits[knight] |= knight_attacks[pop_lsb(targets)];
    }

    // collect the history numbers first, then add them up in vectors
    constexpr int room = 256 + 16;
    int16_t from_to[room];
    int16_t pawns[room];
    int16_t cont[3][room];
    uint8_t loud[256];
    int louds = 0;
    int size = 0;
    for (int k = 0; k < sets.size; k++)
    {
        const move_set& set = sets.sets[k];
        if (set.flag == promo_queen)
        {
            for (bitboard targets = set.to; targets;)
            {
                int to = pop_lsb(targets);
                for (move flag : promo_flags)
                {
                    list.moves[size] = encode_move(to - set.from, to, flag);
                    loud[louds] = size;
                    louds++;
                    size++;
                }
            }
            continue;
        }
        for (bitboard takes = set.flag == en_passant ? set.to : set.to & theirs; takes;)
        {
            loud[louds] = size + popcount(set.to & (bb(pop_lsb(takes)) - 1));
            louds++;
        }

        // a piece attacked by something cheaper should usually move, and walking into such an attack is usually
        // bad. landing safely where it attacks something worth more makes them answer
        int type = set.type;
        bitboard once = 0;
        bitboard twice = 0;
        bitboard lands = hits[type];
        int stay = 0;
        if (type != pawn)
        {
            once = type == king ? by_pawn : cheaper[type] ^ by_pawn;
            twice = type == king ? 0 : by_pawn;
            stay = threat_escape * int((once >> set.from & 1) + 2 * (twice >> set.from & 1));

            // it already hits one, so moving along that line still does
            if ((type == bishop || type == rook) && lands & bb(set.from))
            {
                lands = slider_hits(type, type == bishop ? big : queens, occ ^ bb(set.from));
            }
            lands &= ~once & ~twice;
        }
        const int landing[4] = {stay, stay + attack_bonus, stay - threat_enter, stay - 2 * threat_enter};

        // for pawns from is to - step, so moves and history rows are linear in to for them as well
        int move_step = type == pawn ? 65 : 64;
        int first_move = (set.flag << 12) + (type == pawn ? -set.from : set.from);
        int row_step = type == pawn ? 65 : 1;
        const int16_t* row = history_row + (type == pawn ? -set.from : set.from) * 64;
        int piece_row = (b.side * 6 + type) * 64;
        const int16_t* row0 = cont_rows[0] + piece_row;
        const int16_t* row1 = cont_rows[1] + piece_row;
        const int16_t* row2 = cont_rows[2] + piece_row;
        const int16_t* pawns_row = pawn_row + piece_row;
        for (bitboard targets = set.to; targets;)
        {
            int to = pop_lsb(targets);
            list.moves[size] = first_move + to * move_step;
            from_to[size] = row[to * row_step];
            pawns[size] = pawns_row[to];
            cont[0][size] = row0[to];
            cont[1][size] = row1[to];
            cont[2][size] = row2[to];
            int score = landing[0];
            score = lands >> to & 1 ? landing[1] : score;
            score = once >> to & 1 ? landing[2] : score;
            score = twice >> to & 1 ? landing[3] : score;
            scores[size] = score;
            size++;
        }
    }
    list.size = size;

    // pad with zeros so it can go in blocks of 16
    std::fill_n(scores + size, 16, 0);
    for (int16_t* numbers : {from_to, pawns, cont[0], cont[1], cont[2]})
    {
        std::fill_n(numbers + size, 16, 0);
    }
    for (int i = 0; i < size; i += 16)
    {
        for (int k = i; k < i + 16; k++)
        {
            scores[k] += (from_to[k] * 43 + pawns[k] * 57) / 64 + cont[0][k] * 87 / 64 + cont[1][k] * 79 / 64 + cont[2][k] * 68 / 64;
        }
    }

    // each is in the list once at most, so the sum is its place + 1. 0 is not there
    uint16_t tt_at = 0;
    uint16_t counter_at = 0;
    uint16_t killer_at = 0;
    constexpr move no_such_move = 0xffff;
    std::fill_n(list.moves + size, 16, no_such_move);
    for (int i = 0; i < size; i += 16)
    {
        for (int k = i; k < i + 16; k++)
        {
            uint16_t place = places[k];
            move m = list.moves[k];
            tt_at += m == tt_move ? place : 0;
            counter_at += m == counter ? place : 0;
            killer_at += m == killer ? place : 0;
        }
    }
    if (killer_at)
    {
        scores[killer_at - 1] = 90000;
    }
    if (counter_at)
    {
        scores[counter_at - 1] = 85000;
    }
    for (int k = 0; k < louds; k++)
    {
        if (loud[k] != tt_at - 1)
        {
            scores[loud[k]] = score_loud(b, attacks, list.moves[loud[k]]);
        }
    }
    if (tt_at)
    {
        scores[tt_at - 1] = 1000000;
    }
}

// scoring once and picking the best each time is cheaper than sorting,
// a cutoff usually comes after only a few moves.
// a key is score * 256 + 255 - place, so the largest one says where it is and ties go to the first.
// picked moves and the padding up to a multiple of 16 are used_key
constexpr int used_key = std::numeric_limits<int>::min();

move pick_move(move_list& list, int* scores, int* keys, int i)
{
    int top = used_key;
    for (int j = i / 16 * 16; j < list.size; j += 16)
    {
        for (int k = 0; k < 16; k++)
        {
            top = std::max(top, keys[j + k]);
        }
    }
    int best = 255 - (top & 255);
    std::swap(list.moves[i], list.moves[best]);
    std::swap(scores[i], scores[best]);
    keys[best] = scores[best] * 256 + 255 - best;
    keys[i] = used_key;
    return list.moves[i];
}

// keys for the moves from first on
void make_keys(const move_list& list, const int* scores, int* keys, int first)
{
    for (int i = first; i < list.size; i += 16)
    {
        for (int k = i; k < i + 16; k++)
        {
            keys[k] = scores[k] * 256 + 256 - places[k];
        }
    }
    std::fill_n(keys + list.size, 16, used_key);
}

// picks move i before the last one is searched and starts loading its hash entry
void pick_ahead(const board& b, move_list& list, int* scores, int* keys, int i)
{
    if (i >= list.size)
    {
        return;
    }
    move m = pick_move(list, scores, keys, i);

    // leaves out lost castling rights and new ep squares, a wrong key just wastes the fetch
    int from = from_sq(m);
    int to = to_sq(m);
    int piece = b.squares[from];
    uint64_t key = b.key ^ zobrist.side ^ zobrist.pieces[piece][from] ^ zobrist.pieces[piece][to];
    if (b.squares[to] != no_piece)
    {
        key ^= zobrist.pieces[b.squares[to]][to];
    }
    if (b.ep != no_square)
    {
        key ^= zobrist.ep_file[file_of(b.ep)];
    }
    prefetch(key);
}

// pulls the quiet moves out from first on so pruning can drop the rest in one go. ties keep their old order
void drop_quiets(const board& b, move_list& list, int* scores, int* keys, int first)
{
    int stay[256];
    int count = 0;
    bool tie = false;
    for (int i = first; i < list.size; i++)
    {
        if (is_quiet(b, list.moves[i]))
        {
            continue;
        }
        for (int j = 0; j < count; j++)
        {
            tie |= scores[stay[j]] == scores[i];
        }
        stay[count] = i;
        count++;
    }
    if (tie)
    {
        for (int i = first; i < list.size; i++)
        {
            pick_move(list, scores, keys, i);
        }
    }

    int kept = first;
    for (int i = first; i < list.size; i++)
    {
        if (!is_quiet(b, list.moves[i]))
        {
            list.moves[kept] = list.moves[i];
            scores[kept] = scores[i];
            kept++;
        }
    }
    list.size = kept;
    make_keys(list, scores, keys, first);
}

// drops moves that aren't in keep, both are in the same order
void keep_only(move_list& list, int* scores, const move_list& keep)
{
    int kept = 0;
    for (int i = 0; i < list.size && kept < keep.size; i++)
    {
        if (list.moves[i] == keep.moves[kept])
        {
            list.moves[kept] = list.moves[i];
            scores[kept] = scores[i];
            kept++;
        }
    }
    list.size = kept;
}

int qsearch(const board& b, int alpha, int beta, int ply, bool checked)
{
    td->nodes++;
    check_time();
    if (td->stopped)
    {
        return 0;
    }

    if (ply >= max_ply - 1)
    {
        return nnue_evaluate(td->acc_stack[ply], b);
    }

    td->net_ran[ply] = false;

    // with only a king and pawns left, being stalemated is a real possibility
    if (!checked && !(b.colors[b.side] & ~b.pieces[pawn] & ~b.pieces[king]))
    {
        move_list all;
        generate_moves(b, all);
        if (all.size == 0)
        {
            return 0;
        }
    }

    // any stored result searched at least this deep, so outside the pv its bound can answer here
    bool pv_node = beta - alpha > 1;
    tt_entry entry;
    bool tt_hit = tt_probe(b.key, entry);
    if (tt_hit && !pv_node)
    {
        int score = score_from_tt(entry.score, ply);
        if (tt_cutoff(entry, score, alpha, beta))
        {
            return score;
        }
    }
    move tt_move = tt_hit ? entry.best : no_move;

    int old_alpha = alpha;
    int best = -infinity;
    move best_move = no_move;

    // standing pat: when not in check we can assume doing nothing is at least this good
    if (!checked)
    {
        best = corrected_eval(b, cached_evaluate(b, ply), ply);
        if (tt_hit)
        {
            int score = score_from_tt(entry.score, ply);
            if (tt_beats_eval(entry, score, best))
            {
                best = score;
            }
        }
        if (best >= beta)
        {
            return best;
        }
        alpha = std::max(alpha, best);
    }

    // in check every evasion has to be looked at, not just captures
    move_list list;
    int scores[256 + 16];
    attack_maps theirs = find_attacks(b);
    if (checked)
    {
        make_moves(b, theirs, list, scores, tt_move, ply);
        if (list.size == 0)
        {
            return -mate_score + ply;
        }
    }
    else
    {
        make_captures(b, theirs, list, scores, tt_move);
    }
    alignas(64) int keys[256 + 16];
    make_keys(list, scores, keys, 0);

    int picked = 0;
    for (int i = 0; i < list.size; i++)
    {
        move m = i < picked ? list.moves[i] : pick_move(list, scores, keys, i);

        // a capture that loses material won't help, the stand pat score is already better.
        // score_moves already ran see and put the losing ones last, so the rest lose too
        if (!checked && m == tt_move && !see_at_least(b, theirs, m, 0))
        {
            continue;
        }
        if (!checked && m != tt_move && scores[i] < 0)
        {
            break;
        }

        // in check, once we have a move that doesn't get mated, quiet evasions can wait
        if (checked && best > -mate_bound && is_quiet(b, m))
        {
            continue;
        }

        board next = b;
        make_move(next, m);
        prefetch(next.key);
        update(td->acc_stack[ply + 1], td->acc_stack[ply], b, m);
        bool gives_check = in_check(next);
        evaluate_ahead(next, ply, best_move == no_move && i == 0, gives_check);
        td->stack_piece[ply] = b.squares[from_sq(m)];
        td->stack_to[ply] = to_sq(m);
        pick_ahead(b, list, scores, keys, i + 1);
        picked = i + 2;

        int score = -qsearch(next, -beta, -alpha, ply + 1, gives_check);
        if (td->stopped)
        {
            return 0;
        }

        if (score > best)
        {
            best = score;
            best_move = m;
            alpha = std::max(alpha, score);
            if (alpha >= beta)
            {
                break;
            }
        }
    }

    int bound = upper_bound;
    if (best >= beta)
    {
        bound = lower_bound;
    }
    else if (best > old_alpha)
    {
        bound = exact_bound;
    }
    tt_store(b.key, best_move, score_to_tt(best, ply), 0, bound);
    return best;
}

// null_ok is false right after a null move so we never pass twice in a row.
// cut_node is set where the parent expects this node to fail high.
// excluded is set when checking whether the hash move is singular: search everything but it
int negamax(const board& b, int alpha, int beta, int depth, int ply, bool checked, bool null_ok, bool cut_node, move excluded = no_move)
{
    td->pv_length[ply] = 0;
    td->net_ran[ply] = false;
    if (checked)
    {
        depth++;
    }

    if (depth <= 0)
    {
        return qsearch(b, alpha, beta, ply, checked);
    }

    td->nodes++;
    check_time();
    if (td->stopped)
    {
        return 0;
    }
    td->cutoffs[ply + 2] = 0;
    if (ply == 0)
    {
        td->cutoffs[0] = 0;
        td->cutoffs[1] = 0;
    }

    if (ply > 0)
    {
        if (is_repetition(b, ply))
        {
            return 0;
        }
        // one move from here repeats a position, so we can always get at least a draw
        if (alpha < 0 && upcoming_repetition(b, ply))
        {
            alpha = 0;
            if (alpha >= beta)
            {
                return alpha;
            }
        }

        // the fifty move rule doesn't apply if this move was checkmate
        if (b.halfmove >= 100)
        {
            move_list list;
            generate_moves(b, list);
            return checked && list.size == 0 ? -mate_score + ply : 0;
        }
        if (ply >= max_ply - 1)
        {
            return nnue_evaluate(td->acc_stack[ply], b);
        }

        // syzygy: with the piece count within the loaded tables the result is known
        int wdl = syzygy_probe_wdl(b);
        if (wdl != tb_fail)
        {
            return tb_score(wdl, ply);
        }
    }

    bool pv_node = beta - alpha > 1;

    tt_entry entry;
    bool tt_hit = tt_probe(b.key, entry);
    move tt_move = tt_hit ? entry.best : no_move;

    // pv nodes skip the cutoff so we always get a full line. the hash entry is about the
    // whole node, so it can't answer a search that leaves a move out
    if (tt_hit && !pv_node && excluded == no_move && entry.depth >= depth)
    {
        int score = score_from_tt(entry.score, ply);
        if (tt_cutoff(entry, score, alpha, beta))
        {
            return score;
        }
    }

    // a mate one side has already proven needs no second proof, pv node or not. with helper threads the
    // table fills with these, and a pv node that searches each of them again at full window never ends
    if (tt_hit && pv_node && ply > 0 && excluded == no_move && entry.depth >= depth)
    {
        int score = score_from_tt(entry.score, ply);
        bool exact = entry.bound == exact_bound;
        if ((score >= mate_bound && entry.bound != upper_bound && (exact || score > alpha))
            || (score <= -mate_bound && entry.bound != lower_bound && (exact || score < beta)))
        {
            return score;
        }
    }

    // internal iterative reduction: with no hash move our move ordering is just a guess,
    // so search a bit shallower and let the next iteration come back with a hash move
    if (tt_move == no_move && depth >= 4)
    {
        depth--;
    }

    // null move's hash entry, loads while the net runs
    if (null_ok && !pv_node && !checked && depth >= 3)
    {
        prefetch(b.key ^ zobrist.side);
    }

    // in check the static eval means nothing, every move has to be looked at anyway
    int raw_eval = checked ? -infinity : cached_evaluate(b, ply);
    int static_eval = checked ? -infinity : corrected_eval(b, raw_eval, ply);

    // improving: better than our eval two plies ago (four if we were in check then)
    td->eval_stack[ply] = static_eval;
    bool improving = false;
    if (!checked)
    {
        if (ply >= 2 && td->eval_stack[ply - 2] != -infinity)
        {
            improving = static_eval > td->eval_stack[ply - 2];
        }
        else if (ply >= 4 && td->eval_stack[ply - 4] != -infinity)
        {
            improving = static_eval > td->eval_stack[ply - 4];
        }
        else
        {
            improving = true;
        }
    }

    // the hash score is a better guess than the eval when its bound points the right way. not one
    // from qsearch (depth 0) though, it only looked at captures
    int eval = static_eval;
    if (tt_hit && !checked && excluded == no_move && entry.depth > 0)
    {
        int tt_score = score_from_tt(entry.score, ply);
        if (tt_beats_eval(entry, tt_score, eval))
        {
            eval = tt_score;
        }
    }

    // reverse futility pruning: this close to the leaves, if we're already this far above
    // beta the opponent is very unlikely to catch up in the moves left
    if (!pv_node && !checked && excluded == no_move && depth <= 8 && std::abs(beta) < mate_bound && eval - 136 * (depth - improving) >= beta)
    {
        return eval - (eval - beta) * 500 / 1024;
    }

    // razoring: hopelessly below alpha near the leaves, see if qsearch can save it
    if (!pv_node && !checked && excluded == no_move && depth <= 3 && eval + 269 * depth < alpha)
    {
        int q = qsearch(b, alpha, alpha + 1, ply, checked);
        if (td->stopped)
        {
            return 0;
        }
        if (q <= alpha)
        {
            return q;
        }
    }

    // null move pruning: if we're still above beta after giving the opponent a free move
    // a real search would almost certainly fail high too. not with only pawns left since
    // passing can really be the best move there (zugzwang)
    bitboard our_pieces = b.colors[b.side] & ~b.pieces[pawn] & ~b.pieces[king];
    if (null_ok && !pv_node && !checked && excluded == no_move && depth >= 3 && our_pieces && eval >= beta + 20 + 2 * depth)
    {
        board next = b;
        make_null_move(next);
        prefetch(next.key);
        update(td->acc_stack[ply + 1], td->acc_stack[ply], b, no_move);
        td->early_eval[ply + 1] = no_eval;
        td->keys[td->key_count] = next.key;
        td->key_count++;
        td->stack_piece[ply] = no_piece;
        td->double_extensions[ply + 1] = td->double_extensions[ply];

        int r = (45 + depth * 256 / 50) / 16 + std::clamp((eval - beta) / 512, 0, 3);
        int score = -negamax(next, -beta, -beta + 1, depth - 1 - r, ply + 1, false, false, !cut_node);

        td->key_count--;
        if (td->stopped)
        {
            return 0;
        }

        // a mate found this way isn't proven, don't pass it up
        if (score >= beta)
        {
            return score >= mate_bound ? beta : score;
        }
    }

    attack_maps theirs = find_attacks(b);
    move_list list;
    int scores[256 + 16];
    make_moves(b, theirs, list, scores, tt_move, ply);
    if (list.size == 0)
    {
        return checked ? -mate_score + ply : 0;
    }
    if (ply == 0 && root_keep.size > 0)
    {
        keep_only(list, scores, root_keep);
    }

    alignas(64) int keys[256 + 16];
    make_keys(list, scores, keys, 0);

    int old_alpha = alpha;
    int best = -infinity;
    move best_move = no_move;
    bool tt_capture = tt_move != no_move && !is_quiet(b, tt_move);

    // how many moves so far raised alpha, later moves are less likely to and get reduced more
    int alpha_raises = 0;
    move quiets_tried[256];
    int quiet_count = 0;
    move captures_tried[256];
    int capture_count = 0;

    // late moves another thread was busy with. they get their turn after the rest, when its answer is
    // usually in the hash table
    struct set_aside
    {
        move m;
        int reduction;
    };
    set_aside aside[8];
    int aside_count = 0;
    int aside_quiets = 0;

    int picked = 0;
    for (int i = 0; i < list.size + aside_count; i++)
    {
        const set_aside* again = i >= list.size ? &aside[i - list.size] : nullptr;
        move m = again != nullptr ? again->m : i < picked ? list.moves[i] : pick_move(list, scores, keys, i);
        bool quiet = is_quiet(b, m);

        if (m == excluded)
        {
            continue;
        }

        // futility and see pruning judge a quiet move at the depth lmr would give it
        int prune_depth = depth;
        if (quiet && again == nullptr)
        {
            prune_depth = std::clamp(depth - reductions[std::min(depth, 63)][std::min(i, 63)] / 1024 + scores[i] / 15867, 0, depth);
        }

        // no pruning on the pv, in check, or before some move has escaped mate
        bool can_prune = !pv_node && !checked && best > -mate_bound && again == nullptr;

        // late move pruning: near the leaves, after enough quiet moves the rest basically never matter.
        // this and futility/history pruning only get stricter down the list, so everything left goes
        if (can_prune && quiet && depth <= 6 && quiet_count + aside_quiets >= (improving ? 4 + depth * depth * 70 / 64 : (4 + depth * depth * 70 / 64) * 52 / 100))
        {
            drop_quiets(b, list, scores, keys, i + 1);
            continue;
        }

        // futility pruning: a quiet move can't gain much material, so if even a generous
        // margin on top of the static eval doesn't reach alpha it's not worth searching
        if (can_prune && quiet && prune_depth <= 8 && eval + 136 + 169 * prune_depth - 2 * improving + scores[i] * 3 / 1024 <= alpha)
        {
            drop_quiets(b, list, scores, keys, i + 1);
            continue;
        }

        // a quiet move that just hangs the piece near the leaves
        if (can_prune && quiet && prune_depth <= 9 && !see_at_least(b, theirs, m, -90 * prune_depth - scores[i] * 2 / 1024))
        {
            continue;
        }

        // a capture that loses a lot of material this close to the leaves isn't worth a search.
        // only ones score_moves already found losing (negative score) need see run again
        if (can_prune && !quiet && depth <= 6 && scores[i] < 0 && !see_at_least(b, theirs, m, -96 * depth))
        {
            continue;
        }

        // a quiet move with a very bad history this close to the leaves isn't worth a search
        if (can_prune && quiet && depth <= 6 && scores[i] < -1849 * depth)
        {
            drop_quiets(b, list, scores, keys, i + 1);
            continue;
        }

        // singular extension: if every other move falls well short of what the hash says
        // this move is worth, it's the only good move here and deserves a deeper look
        int extension = 0;
        if (ply > 0 && depth >= 5 && m == tt_move && excluded == no_move
            && entry.depth >= depth - 3 && entry.bound != upper_bound && std::abs(entry.score) < mate_bound)
        {
            int tt_score = score_from_tt(entry.score, ply);
            int singular_beta = tt_score - 16 * depth / 8;
            int score = negamax(b, singular_beta - 1, singular_beta, (depth - 1) / 2, ply, checked, false, cut_node, m);

            // that search ran at this ply too, don't let its line leak out as ours
            td->pv_length[ply] = 0;
            if (td->stopped)
            {
                return 0;
            }

            if (score < singular_beta)
            {
                extension = 1;

                // way below, so it's really the only move
                if (!pv_node && score < singular_beta - 20 && td->double_extensions[ply] < 7)
                {
                    extension = 2;
                }
            }
            else if (singular_beta >= beta)
            {
                // multi cut: even without the hash move something beats beta
                return singular_beta;
            }
            else if (tt_score >= beta || cut_node)
            {
                // the hash move has company and the node should fail high either way, look less deep
                extension = -1;
            }
        }
        // near the leaves the eval says fail low but a search said this move does better, look a ply further
        if (m == tt_move && depth < 4 && ply > 0 && !pv_node && !checked && excluded == no_move
            && entry.bound == lower_bound && static_eval <= alpha - 49)
        {
            extension = 1;
        }
        // recaptures on the pv keep material even, look a bit further
        if (pv_node && ply > 0 && is_capture(b, m) && to_sq(m) == td->stack_to[ply - 1])
        {
            extension = std::max(extension, 1);
        }
        int new_depth = depth - 1 + extension;

        board next = b;
        make_move(next, m);
        prefetch(next.key);
        update(td->acc_stack[ply + 1], td->acc_stack[ply], b, m);
        bool gives_check = in_check(next);
        evaluate_ahead(next, ply, i == 0, gives_check);
        td->keys[td->key_count] = next.key;
        td->key_count++;
        td->stack_piece[ply] = b.squares[from_sq(m)];
        td->stack_to[ply] = to_sq(m);
        td->stack_from[ply] = from_sq(m);
        td->double_extensions[ply + 1] = td->double_extensions[ply] + (extension == 2 ? 1 : 0);

        pick_ahead(b, list, scores, keys, i + 1);
        picked = i + 2;

        // first move gets a full window, the rest only have to prove they're
        // no better with a cheap zero window search unless they surprise us
        uint64_t nodes_before = td->nodes;
        std::atomic<uint64_t>* marked = nullptr;
        int score;
        int beats = 1;
        if (i == 0)
        {
            score = -negamax(next, -beta, -alpha, new_depth, ply + 1, gives_check, true, !pv_node && !cut_node);
        }
        else
        {
            // late move reductions: quiet moves this far down the list rarely turn out best,
            // search them shallower and only go full depth if they beat alpha anyway
            int reduction = again != nullptr ? again->reduction : 0;
            if (again == nullptr && depth >= 3 && quiet && !checked && !gives_check)
            {
                // summed in 1024ths of a ply, so a term can weigh less than a whole one
                int r = reductions[std::min(depth, 63)][std::min(i, 63)];
                if (pv_node)
                {
                    r -= 994;
                }

                // moves that keep working elsewhere get searched deeper, ones that don't get cut more.
                // scores[i] is the move's history score, about +-49000 at most
                r -= scores[i] / 15867 * 1024;
                r += scores[i] * 239 / 16384;
                if (!pv_node && scores[i] < 0)
                {
                    r += 566;
                }
                if (m == td->killers[ply])
                {
                    r -= 780;
                }
                if (alpha_raises > 0)
                {
                    r += 1146;
                }
                if (!improving)
                {
                    r -= 69;
                }
                if (tt_capture)
                {
                    r += 146;
                }
                // a node expected to fail high rarely needs its late moves
                if (cut_node)
                {
                    r += 1075;
                }
                if (ply == 0)
                {
                    r += 27;
                }
                if (td->cutoffs[ply + 1] > 2)
                {
                    r += 174;
                }
                r -= std::clamp(alpha - eval, 0, 512) * 509 / 512;
                reduction = std::clamp(r / 1024, 0, depth - 2);
            }

            // mark this position as being searched. if another thread is already there do something else first
            if (pool.size() > 1 && excluded == no_move && new_depth - reduction >= 3)
            {
                std::atomic<uint64_t>& here = busy[(next.key >> 32) % 4096];
                bool taken = here.exchange(next.key) == next.key;
                if (taken && again == nullptr && aside_count < 8)
                {
                    aside[aside_count] = {m, reduction};
                    aside_count++;
                    aside_quiets += quiet;
                    td->key_count--;
                    continue;
                }
                marked = &here;
            }

            score = -negamax(next, -alpha - 1, -alpha, new_depth - reduction, ply + 1, gives_check, true, true);
            if (score > alpha && reduction > 0)
            {
                // a big surprise gets a deeper look, a marginal one a shallower one
                int research_depth = new_depth;
                beats++;
                if (score > best + 31 + 2 * new_depth)
                {
                    research_depth++;
                }
                else if (score < best + 4)
                {
                    research_depth--;
                }
                score = -negamax(next, -alpha - 1, -alpha, research_depth, ply + 1, gives_check, true, !cut_node);
            }
            if (score > alpha && score < beta)
            {
                beats++;
                score = -negamax(next, -beta, -alpha, new_depth, ply + 1, gives_check, true, false);
            }
        }

        if (marked != nullptr)
        {
            *marked = 0;
        }
        td->key_count--;
        if (ply == 0)
        {
            td->root_nodes[from_sq(m)][to_sq(m)] += td->nodes - nodes_before;
        }
        if (td->stopped)
        {
            return 0;
        }

        if (score > best)
        {
            best = score;
        }

        if (score > alpha)
        {
            alpha = score;
            best_move = m;
            alpha_raises++;

            td->pv[ply][0] = m;
            for (int j = 0; j < td->pv_length[ply + 1]; j++)
            {
                td->pv[ply][j + 1] = td->pv[ply + 1][j];
            }
            td->pv_length[ply] = td->pv_length[ply + 1] + 1;

            if (alpha >= beta)
            {
                td->cutoffs[ply]++;

                // reward the move that cut off and punish the ones tried before it
                int bonus = history_bonus(depth);
                if (quiet)
                {
                    td->killers[ply] = m;
                    if (ply >= 1 && td->stack_piece[ply - 1] != no_piece)
                    {
                        learned->counter_move[td->stack_piece[ply - 1]][td->stack_to[ply - 1]] = m;
                    }
                    // a move that kept beating searches meant to dismiss it earns more
                    update_quiet(b, m, ply, bonus * (34 * (beats - 1) + 64) / 64);
                    for (int j = 0; j < quiet_count; j++)
                    {
                        update_quiet(b, quiets_tried[j], ply, -bonus * 92 / 100);
                    }
                }
                else if (is_capture(b, m))
                {
                    update_capture(b, m, bonus);
                }
                for (int j = 0; j < capture_count; j++)
                {
                    update_capture(b, captures_tried[j], -bonus);
                }
                break;
            }
        }

        if (quiet)
        {
            quiets_tried[quiet_count] = m;
            quiet_count++;
        }
        else if (is_capture(b, m))
        {
            captures_tried[capture_count] = m;
            capture_count++;
        }
    }

    int bound = upper_bound;
    if (best >= beta)
    {
        bound = lower_bound;
    }
    else if (alpha > old_alpha)
    {
        bound = exact_bound;
    }
    // a search that left a move out says nothing reliable about the whole node
    if (excluded != no_move)
    {
        return best;
    }

    // nothing worked for us here, so the quiet move that got the opponent here was a good one
    if (best_move == no_move && ply >= 1 && td->stack_piece[ply - 1] != no_piece && b.halfmove > 0)
    {
        apply_bonus(learned->history[b.side ^ 1][td->stack_from[ply - 1]][td->stack_to[ply - 1]], history_bonus(depth));
    }

    tt_store(b.key, best_move, score_to_tt(best, ply), depth, bound);

    // only learn from results that say something about the eval: not in check, not when a
    // capture won (that's material the eval can't see), and the bound has to point the right way
    bool quiet_best = best_move == no_move || is_quiet(b, best_move);
    bool bound_agrees = !(bound == lower_bound && best <= static_eval) && !(bound == upper_bound && best >= static_eval);
    if (!checked && quiet_best && bound_agrees)
    {
        update_correction(b, raw_eval, best, depth, ply);
    }

    // fail firm: a cutoff score far above beta is mostly luck of the window, pull it toward beta,
    // less so the deeper the search behind it
    if (!pv_node && best >= beta && std::abs(best) < mate_bound && std::abs(beta) < mate_bound)
    {
        return (best * depth * 94 + beta * 100) / (depth * 94 + 100);
    }
    return best;
}

// every thread's nodes, the others' read while they still run (close enough for info lines)
uint64_t total_nodes()
{
    uint64_t total = 0;
    for (thread_data* p : pool)
    {
        total += p->nodes;
    }
    return total;
}

void print_info(int depth, int score)
{
    std::ostringstream info;
    info << "info depth " << depth << " score ";
    if (std::abs(score) >= mate_bound)
    {
        // uci wants moves to mate, not plies
        int moves = (mate_score - std::abs(score) + 1) / 2;
        info << "mate " << (score > 0 ? moves : -moves);
    }
    else
    {
        // search units are about 2.5 times the usual ones, print so +1.00 wins half the games
        info << "cp " << score * 2 / 5;
    }

    int ms = elapsed_ms();
    uint64_t all = total_nodes();
    info << " nodes " << all << " nps " << all * 1000 / std::max(ms, 1) << " time " << ms << " pv";
    for (int i = 0; i < td->pv_length[0]; i++)
    {
        info << " " << move_to_uci(td->pv[0][i]);
    }
    send(info.str());
}

// fathom's moves don't carry our flags, so compare the squares and the promotion piece
bool same_tb_move(move m, move tb)
{
    return from_sq(m) == from_sq(tb) && to_sq(m) == to_sq(tb)
        && is_promotion(m) == is_promotion(tb) && (!is_promotion(m) || promo_type(m) == promo_type(tb));
}

// one iteration at depth: a small window around the last score first, widened whenever the result
// lands outside it. false if the search was stopped partway, score is only updated by a full result
bool iterate(const board& b, int depth, int& score)
{
    int window = 25;
    int alpha = -infinity;
    int beta = infinity;
    if (depth >= 4)
    {
        alpha = std::max(score - window, -infinity);
        beta = std::min(score + window, infinity);
    }

    // after a fail high search the root a bit shallower, it's usually just confirming
    int fail_highs = 0;
    while (true)
    {
        int result = negamax(b, alpha, beta, std::max(1, depth - fail_highs), 0, in_check(b), true, false);
        if (td->stopped)
        {
            return false;
        }

        if (result <= alpha)
        {
            alpha = std::max(alpha - window, -infinity);
            fail_highs = 0;
        }
        else if (result >= beta)
        {
            beta = std::min(beta + window, infinity);
            fail_highs++;
        }
        else
        {
            score = result;
            return true;
        }
        window = window * 194 / 100;
    }
}

// set up a thread's per search state for a new root
void start_thread_search(const board& b, const std::vector<uint64_t>& game_keys)
{
    td->nodes = 0;
    td->stopped = false;
    std::memset(td->root_nodes, 0, sizeof(td->root_nodes));
    refresh(td->acc_stack[0], b);
    td->early_eval[0] = no_eval;
    int first = std::max(int(game_keys.size()) - max_game_keys, 0);
    td->key_count = 0;
    for (int i = first; i < int(game_keys.size()); i++)
    {
        td->keys[td->key_count] = game_keys[i];
        td->key_count++;
    }
    td->double_extensions[0] = 0;
    for (int i = 0; i < max_ply; i++)
    {
        td->killers[i] = no_move;
    }
}

// with go infinite the gui expects bestmove only after it sends stop
void wait_if_infinite(const search_limits& limits)
{
    while (limits.infinite && !stop_requested)
    {
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
}

struct helper_job
{
    board b;
    std::vector<uint64_t> keys;
    int id;
    int max_depth;
};

// a helper thread searches the same root into the same tables until the main thread is done (lazy smp).
// setting aside the late moves another thread is at keeps them apart
void* run_helper(void* arg)
{
    helper_job* job = static_cast<helper_job*>(arg);
    td = pool[job->id];
    start_thread_search(job->b, job->keys);
    int score = 0;
    int depth = 1;
    while (depth <= job->max_depth && !stop_all.load())
    {
        td->root_depth = depth;
        td->stopped = false;
        iterate(job->b, depth, score);
        depth = std::max(depth + 1, main_done.load() + 1);
    }
    delete job;
    return nullptr;
}

}

search_result search(const board& b, const std::vector<uint64_t>& game_keys, const search_limits& limits)
{
    start_time = std::chrono::steady_clock::now();
    td = pool[0];
    set_time_limits(b.side, b.fullmove, limits);
    node_limit = limits.nodes;
    tt_new_search();
    start_thread_search(b, game_keys);

    // fall back to any legal move in case we're stopped before depth 1 finishes
    move_list root_moves;
    generate_moves(b, root_moves);
    move best_move = root_moves.size > 0 ? root_moves.moves[0] : no_move;

    // tb root: a win or loss plays the table's move (dtz, so wins convert before the 50 move rule). a draw
    // searches normally but only over the moves that hold it
    move tb_move = no_move;
    move_list tb_holds;
    int tb = root_moves.size > 0 ? syzygy_probe_root(b, tb_move, tb_holds) : tb_fail;
    root_keep.size = 0;
    for (move m : root_moves)
    {
        for (move hold : tb_holds)
        {
            if (same_tb_move(m, hold))
            {
                root_keep.add(m);
            }
        }
    }
    if (root_keep.size > 0)
    {
        best_move = root_keep.moves[0];
    }
    else if (tb != tb_fail)
    {
        for (move m : root_moves)
        {
            if (same_tb_move(m, tb_move))
            {
                int score = tb_score(tb, 0);
                if (!limits.silent)
                {
                    send("info depth 1 score cp " + std::to_string(score) + " nodes 0 tbhits 1 pv " + move_to_uci(m));
                    wait_if_infinite(limits);
                    send("bestmove " + move_to_uci(m));
                }
                return {m, score, 0};
            }
        }
    }

    int max_depth = max_ply - 1;
    if (limits.depth > 0)
    {
        max_depth = std::min(limits.depth, max_depth);
    }

    int score = 0;

    // how many iterations in a row came back with the same best move
    int stability = 0;

    // the last iteration's score, a drop means we found trouble
    int last_score = 0;

    stop_all = false;
    main_done = 0;
    std::vector<pthread_t> helpers;
    for (int id = 1; id < int(pool.size()) && root_moves.size > 0; id++)
    {
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setstacksize(&attr, 64 << 20);
        pthread_t thread;
        if (pthread_create(&thread, &attr, run_helper, new helper_job{b, game_keys, id, max_depth}) == 0)
        {
            helpers.push_back(thread);
        }
        pthread_attr_destroy(&attr);
    }

    for (int depth = 1; depth <= max_depth && root_moves.size > 0; depth++)
    {
        if (!iterate(b, depth, score))
        {
            break;
        }

        main_done = depth;
        stability = td->pv[0][0] == best_move ? std::min(stability + 1, 4) : 0;
        best_move = td->pv[0][0];
        if (!limits.silent)
        {
            print_info(depth, score);
        }

        // in a normal clock game spend less time when the best move keeps coming back the
        // same, more when it just changed. 168% of the target down to 72%
        int target = soft_limit;
        if (limits.has_clock && limits.movetime == 0)
        {
            target = soft_limit * (168 - 24 * stability) / 100;

            // think longer when the score just dropped, up to 50% more
            if (depth >= 6 && score < last_score)
            {
                target = target * (100 + std::min(last_score - score, 100) / 2) / 100;
            }

            // the less of the search went into the best move the closer the call: twice the
            // target with none of the nodes down to 60% with all of them
            if (depth >= 6 && td->nodes > 0)
            {
                int share = int(td->root_nodes[from_sq(best_move)][to_sq(best_move)] * 100 / td->nodes);
                // in 64 bits, with a minute or two per move this overflows an int
                target = int(int64_t(target) * (144 - share) * 136 / 10000);
            }
        }
        last_score = score;

        // the next iteration usually takes longer than all the ones before it together
        if (soft_limit > 0 && elapsed_ms() >= target * 85 / 100)
        {
            break;
        }
        if (limits.soft_nodes > 0 && td->nodes >= limits.soft_nodes)
        {
            break;
        }
    }

    wait_if_infinite(limits);
    stop_all = true;
    for (pthread_t thread : helpers)
    {
        pthread_join(thread, nullptr);
    }

    if (!limits.silent)
    {
        send("bestmove " + (best_move == no_move ? std::string("0000") : move_to_uci(best_move)));
    }
    return {best_move, score, total_nodes()};
}

void set_threads(int count)
{
    count = std::clamp(count, 1, 256);
    while (int(pool.size()) < count)
    {
        // a machine that can't hold another thread's tables gets fewer threads instead of a crash
        thread_data* data = static_cast<thread_data*>(alloc_table(sizeof(thread_data)));
        if (data == nullptr)
        {
            break;
        }
        pool.push_back(data);
    }
    while (int(pool.size()) > count)
    {
        free_table(pool.back());
        pool.pop_back();
    }
}

void init_search()
{
    eval_cache = static_cast<uint64_t*>(alloc_table(eval_cache_size * sizeof(uint64_t)));
    set_threads(1);
    init_cuckoo();
    learned = static_cast<learned_tables*>(alloc_table(sizeof(learned_tables)));
    for (int depth = 1; depth < 64; depth++)
    {
        for (int i = 1; i < 64; i++)
        {
            reductions[depth][i] = int(1024 * (0.35 + std::log(depth) * std::log(i) / 2.53));
        }
    }
}

void clear_search()
{
    tt_clear();
    std::memset(learned, 0, sizeof(learned_tables));
}
