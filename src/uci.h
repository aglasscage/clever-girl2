#pragma once

#include <string>

void uci_loop();

// writes one line to the gui, safe to call from the search thread
void send(const std::string& line);
