# clang's build is 4-6% faster than gcc's on x86, on linux its -flto needs lld
CXX = clang++
CC = clang
FLAGS = -std=c++20 -Wall -Wextra -pthread -Ibuild
ifeq ($(shell uname -s),Linux)
FLAGS += -fuse-ld=lld
endif
# windows gives the uci thread 1 mb of stack, a search that has to run there needs most of that
STACK =
ifneq (,$(findstring windows,$(shell $(CXX) -dumpmachine)))
STACK = -Wl,--stack,8388608
endif
CFLAGS = -std=c99 -Wall -O3 -DNDEBUG
SRC = $(wildcard src/*.cpp)
LIB = $(filter-out src/main.cpp, $(SRC))
NET = nets/default.bin
# native = this machine, release builds pick a level that runs elsewhere, e.g. make ARCH=x86-64-v3
ARCH = native

all: build/net.h
	$(CC) $(CFLAGS) -march=$(ARCH) -c -o build/tbprobe.o src/fathom/tbprobe.c
	$(CXX) $(FLAGS) -O3 -DNDEBUG -flto -march=$(ARCH) $(SRC) build/tbprobe.o $(STACK) -o build/clever-girl2

debug: build/net.h
	$(CC) $(CFLAGS) -c -o build/tbprobe.o src/fathom/tbprobe.c
	$(CXX) $(FLAGS) -g -fsanitize=address,undefined $(SRC) build/tbprobe.o -o build/clever-girl2-debug

perft: build/net.h
	$(CC) $(CFLAGS) -march=$(ARCH) -c -o build/tbprobe.o src/fathom/tbprobe.c
	$(CXX) $(FLAGS) -O3 -DNDEBUG -flto -march=$(ARCH) tests/perft.cpp $(LIB) build/tbprobe.o -o build/perft
	./build/perft

# the net gets built into the binary as a byte array, read only so it can be shared, 60 bytes of
# padding first so the weights after the 4 byte marker are 64 byte aligned
build/net.h: $(NET)
	mkdir -p build
	(head -c 60 /dev/zero; cat $(NET)) > build/net.bin
	xxd -i -n default_net build/net.bin | sed 's/^unsigned char/alignas(64) const unsigned char/; s/^unsigned int/const unsigned int/' > build/net.h

clean:
	rm -rf build
