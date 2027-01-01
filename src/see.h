#pragma once

#include "movegen.h"

// static exchange eval: does the move win at least threshold once the captures on its square play out,
// cheapest piece first, either side can stop. ignores pins and checks
bool see_at_least(const board& b, const attack_maps& theirs, move m, int threshold);
