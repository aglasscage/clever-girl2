# clever girl in x86-64 assembly, the same search as the c++. make, then obj/clever-girl2 bench
# needs clang, python3 and numpy. on a mac it builds for rosetta, good for checking but not for timing
CC = clang
NET = ../nets/default.bin
FATHOM = ../src/fathom
SRC = init.S gen.S see.S acc.S nnue.S data.S search.S main.S uci.S
OBJ = $(SRC:%.S=obj/%.o) obj/tb.o obj/tbprobe.o
ifeq ($(shell uname),Darwin)
ARCH = -arch x86_64 -DNOBMI
endif

all: obj/clever-girl2

obj/clever-girl2: $(OBJ)
	$(CC) $(ARCH) $(OBJ) -pthread -o $@

obj/%.o: %.S defs.inc nnue_kernels.inc nnue_512.inc direct.inc | obj
	$(CC) $(ARCH) $(DEFS) -c $< -o $@

# the tablebase code is c, the same library the c++ engine uses
obj/tb.o: tb.c $(FATHOM)/tbprobe.h | obj
	$(CC) $(ARCH) -O2 -Wall -Wextra -c $< -o $@

obj/tbprobe.o: $(FATHOM)/tbprobe.c $(FATHOM)/tbchess.c $(FATHOM)/tbprobe.h | obj
	$(CC) $(ARCH) -O2 -c $< -o $@

obj/data.o: gen/ft.bin
obj/init.o: gen/consts.bin

# make win: obj/clever-girl2.exe with a clang that builds for windows (llvm-mingw has one)
WINCC = x86_64-w64-mingw32-clang
WINOBJ = $(SRC:%.S=obj/win/%.o) obj/win/windows.o obj/win/tb.o obj/win/tbprobe.o

win: obj/clever-girl2.exe

obj/clever-girl2.exe: $(WINOBJ)
	$(WINCC) $(WINOBJ) -static -Wl,--stack,8388608 -o $@

obj/win/%.o: %.S defs.inc nnue_kernels.inc nnue_512.inc direct.inc | obj/win
	$(WINCC) $(DEFS) -c $< -o $@

obj/win/%.o: %.c $(FATHOM)/tbprobe.h | obj/win
	$(WINCC) -O2 -Wall -Wextra -c $< -o $@

obj/win/tbprobe.o: $(FATHOM)/tbprobe.c $(FATHOM)/tbchess.c $(FATHOM)/tbprobe.h | obj/win
	$(WINCC) -O2 -c $< -o $@

obj/win/data.o: gen/ft.bin
obj/win/init.o: gen/consts.bin

obj/win:
	mkdir -p obj/win

gen/ft.bin: $(NET) tools/net.py
	mkdir -p gen
	python3 tools/net.py $(NET) gen/ft.bin gen/small.bin gen/small_z.bin

gen/consts.bin: tools/consts.py magics.inc
	mkdir -p gen
	python3 tools/consts.py gen/consts.bin

obj:
	mkdir -p obj
