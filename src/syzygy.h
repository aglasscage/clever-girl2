#pragma once

#include "board.h"

enum
{
    tb_win = 1,
    tb_draw = 0,
    tb_loss = -1,
    tb_fail = -2
};

// load syzygy tablebases from one or more folders, split by : (; on windows). silent if not
// found. returns the piece count the tables cover (0 means nothing loaded)
int syzygy_init(const char* path);

// probe wdl from the side to move's point of view: tb_win, tb_draw, tb_loss, or tb_fail
int syzygy_probe_wdl(const board& b);

// find the best move at the root. writes it to out_move, returns tb_win, tb_draw, tb_loss or tb_fail.
// in a plain draw holds gets every move that keeps it
int syzygy_probe_root(const board& b, move& out_move, move_list& holds);
