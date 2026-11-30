#pragma once

#include <cstddef>

// zeroed memory for the big tables (tt, eval cache, histories). 2 mb aligned and asks for 2 mb pages.
// null if the machine can't give that much, free with free_table
void* alloc_table(size_t bytes);
void free_table(void* table);
