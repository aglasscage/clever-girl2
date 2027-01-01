// What everything shares: registers, where things live, small macros. The tables, ply entries and frames are
// laid out as in the arm64 engine.
//
// Built with NOBMI the bit tricks use plain instructions, so rosetta can run it.

    .intel_syntax noprefix

#ifdef __APPLE__
#define UNDER(x) _##x
#define C(x) UNDER(x)
#define RODATA .section __TEXT,__const
#elif defined(_WIN32)
#define C(x) x
#define RODATA .section .rdata,"dr"
// the system calls go to windows.c, which also has the real main
#define SYSTEM_IN_C
#define main asm_main
#define munmap win_munmap
#define write win_write
#define read win_read
#define strcmp win_strcmp
#define usleep win_usleep
#define clock_gettime win_clock_gettime
#define pthread_create win_pthread_create
#define pthread_join win_pthread_join
#else
#define C(x) x
#define RODATA .section .rodata,"a",@progbits
    .section .note.GNU-stack,"",@progbits   // no code on the stack
    .text
#endif

// ---------------------------------------------------------------- registers
// these never change meaning while a search runs. everything else is free at every call: what a node still
// needs afterwards is in its frame
#define rT rbp          // this thread's tables, constants included
#define rF rbx          // the current node's frame
#define rP r15          // the current ply's entry in the ply table
#define wP r15d

// ---------------------------------------------------------------- numbers
#define INF 32001
#define MATE 32000
#define MATE_BOUND 31872
#define MAX_PLY 128
#define NO_PIECE 12
#define NO_SQ 64
#define NO_PIDX 768

// ---------------------------------------------------------------- a move
// 32 bits. the low 16 are the move itself, that's what the hash table, killers and so on hold
//   0-5 to, 6-11 from, 12-15 flag, 16-25 piece * 64 + to, 26-29 captured type, 31 quiet
// nothing captured is 6 for white and 12 for black, which with the other side's 6 or 0 on top is
// always row 12 of the piece keys, a row of zeros
#define FL_DOUBLE 1
#define FL_EP 2
#define FL_CASTLE 3
#define FL_PROMO 4      // knight, bishop, rook, queen from here
#define MV_PIDX 16
#define MV_CAP 26
#define MV_QUIET 0x80000000

// ---------------------------------------------------------------- constant tables, off rT + T_K
#define K_ZOB 0         // [13][64] u64
#define K_ZCAST 6656    // [16] u64
#define K_ZEP 6784      // [8] u64
#define K_ZSIDE 6848    // u64
#define K_DCNT 6912     // [16] u64, what taking a piece of this code does to the counts
#define K_LMP 7040      // [2][8] u8, late move limits by improving and depth
#define K_CM 7104       // [64] u8, castling rights that survive a move touching this square
#define K_KVX 7168      // [2][64] u32, the view code for a king on this square
#define K_VALS 7680     // [16] u32 piece values by code
#define K_TAKEN 7872    // [16] u32, values by what a move word says it takes: six types, more is nothing
#define K_RSQ 7744      // [16] u64, squares that touch these castling rights
#define K_LINES 8192    // [64][4] u64, diagonal, antidiagonal, rank, file, without the square
#define K_KNIGHT 10240  // [64] u64
#define K_KING 10752
#define K_PAWNW 11264   // what a white pawn on the square attacks
#define K_PAWNB 11776
#define K_RED 12288     // [64][64] i16
#define K_BETWEEN 20480 // [64][64] u64
#define K_LINE 53248
#define K_BLOOM 86016   // 65536 bits, which key differences one move can make
#define K_CUCKOO 94208  // [8192] u64
#define K_CMOVES 159744 // [8192] u16
#define K_MAGIC 176128  // [2][64] of blocker mask, multiplier, where the attacks are, nothing
#define K_SIZE 180224

// ---------------------------------------------------------------- a thread's tables, off rT
// rT is 1 MB aligned and ply 127's entry sits at 16384 from it, so bit 14 of a ply entry's address says the
// line is as long as it may get
#define EVAL_SLOTS 4194304
#define T_TTBASE 0      // hash table, a 128 byte line per bucket: 4 entries, then 8 evals
#define T_TTMASK 8      // of the entry number, low two bits clear
#define T_AGE 16        // u32, which search this is
#define T_ID 20         // u32
#define T_NET 24        // where the kernels for each piece count are
#define T_FT 32         // first layer weights
#define T_TOTAL 40      // nodes counted so far, not counting what T_LEFT still has to run
#define T_NODELIMIT 48
#define T_DEADLINE 56   // when to stop, in clock ticks, 0 never
#define T_ABORTSP 64
#define T_ROOTDEPTH 72
#define T_LEFT 76       // u32, nodes left until the clock is looked at
#define T_SMP 80        // u32, are there other threads
#define T_SCORE 84      // u32, of the last finished depth
#define T_TRACE 88      // where the next trace record goes, only in a tracing build
#define T_REPORT 96     // called after every finished depth, nonzero stops the search
#define T_ITER 104      // u32, the depth being searched
#define T_LEARNED 112   // whose T_COUNTER and T_HIST to T_PAIR we read and write: the first thread's, for all
#define T_TAKE 120      // u32, the main thread leaves its depth, a helper has finished it
#define T_MEN 124       // u32, the tablebases know positions with up to this many pieces, 0 without any
#define T_KEYS 128      // [648] u64, every position from the game on
#define T_COUNTER 5312  // [769] u16
#define T_PVLEN 6912    // [130] u8
#define T_LOGN 7048     // u64, history changes so far
#define T_SPARE 7056    // u16, nobody needs it
#define T_EVALBASE 7064 // evals by key, if they aren't next to the hash lines (EVALS_APART)
#define T_SUMS 7104     // [13][8] i32, a kernel's sums between widenings
#define T_HALF 7552     // the kernel's second half: weights to add, to take off, more to take off or 0. then two registers
#define T_PLYROOM 7744
#define T_PLY0 8256     // 64 byte ply entries, 8 before the root so looking back needs no test
#define T_HIST 20480    // [2][64*64] i16
#define T_CAPH 36864    // [768][8] i16
#define T_CORR 53248    // [2][16384] i16
#define T_PCORR 118784  // [2 side][2 color][16384] i16
#define T_CONT 249856   // [769][1024] i16
#define T_PAWNH 1826816 // [1024][1024] i16
#define T_PAIR 3923968  // [2][770][1024] i16
#define T_PAIRSIDE 1576960
#define T_MEMO 7077888  // [4096] u64
#define T_ROOTN 7110656 // [4096] u64
#define T_PV 7143424    // [128][128] u16
#define T_FINNY 7176192 // [2][32] of 2 KB values + the board they stand for
#define T_FRAMES 7331840
#define T_ACC 8130560   // [132] of 4 KB
#define T_K 8675328     // the constants
#define T_LOG 8855552   // [131072] of u32 offset from T_LEARNED, i16 what was there: the last changes, round and round
#define T_SIZE 9904128

#define COL 2048        // a first layer column
#define FINNY_SIZE 2176
#ifndef TICK
#define TICK 1024      // nodes between looks at the clock
#endif

// ---------------------------------------------------------------- what all threads share, off C(shared)
// -DLEAD: whoever finishes a depth first takes everybody to the next one, and odd helpers start a ply ahead
#ifndef DEFER
#define DEFER 3         // late moves at least this deep wait while another thread searches the same position
#endif
#define E_STOPALL 0     // u32, the main thread is done, helpers stop
#define E_DONE 4        // u32, the last depth anybody finished, who's still on that one moves on
#define E_SCORE 8       // u32, and what came out
#define E_STOPREQ 64    // u32, the gui wants its move
#define E_POOL 128      // [64] u64, the threads' tables
#define E_THREADS 640   // u32, how many
#define E_HASHMB 644    // u32
#define E_HASHBASE 648
#define E_HASHMASK 656
#define E_HASHBYTES 664
#define E_AGE 672       // u32
#define E_OVERHEAD 676  // u32, ms
#define E_SEARCHING 680 // u32
#define E_LOCK 684      // u32, for whole lines of output
#define E_SEARCHER 688  // the thread that searches
#define E_TIDS 696      // [64] the helpers
#define E_START 1208    // when the search started
#define E_TIME 1216     // [2] i32, what go said
#define E_INC 1224      // [2] i32
#define E_NODES 1232    // u64
#define E_MOVESTOGO 1240
#define E_MOVETIME 1244
#define E_DEPTH 1248
#define E_INFINITE 1252
#define E_CLOCK 1256
#define E_SILENT 1260
#define E_SOFT 1264     // i32, ms
#define E_HARD 1268
#define E_BEST 1272     // u32, the move to play so far
#define E_STABLE 1276   // iterations in a row with the same best move
#define E_LAST 1280     // the last iteration's score
#define E_FULLMOVE 1284
#define E_SIDE 1288
#define E_KEYN 1292     // positions in the game so far
#define E_INPOS 1296    // u32, where we are in the input
#define E_INEND 1300
#define E_EVALBASE 1304 // evals by key, if they aren't next to the hash lines
#define E_ROOT 1344     // [192] the position to search, the first part of a frame
#define E_KEYS 1536     // [1024] u64
#define E_IN 9728       // [65536] input
#define E_BUSY 75264    // [4096] u64, positions some thread is searching as a late move
#define E_LEADLOCK 108032 // u32, for the next two and E_DONE, E_SCORE
#define E_LEADLEN 108036 // u32
#define E_LEADPV 108040 // [128] u16, the line that came with the last finished depth
#define E_MEN 108296    // u32, as T_MEN
#define E_KEEPN 108300  // u32, how many root moves hold a draw the tablebases know, 0 if any may be played
#define E_KEEP 108304   // [200] u16, those
#define E_SIZE 108736
#define MAX_THREADS 64

// ---------------------------------------------------------------- a ply entry
#define P_SIZE 64
#define P_WORD 0        // the move made from here, 32 bits as above
#define P_EVAL 4        // static eval, -INF in check
#define P_CUT 8         // cutoffs among this ply's nodes
#define P_KILL 12
#define P_ACCP 16       // where this ply's accumulator is, a null move points at its parent's
#define P_READY 24      // u16, is it up to date
#define P_RAN 26        // u16, the net ran for this position
#define P_MARK 28       // u32, one more than the slot in E_BUSY that says this ply's child is being searched, or 0
#define P_VIEW 32       // [2] u32 view codes
#define P_FRAME 40
#define P_OWN 48
#define P_KEYP 56       // where this ply's key goes in T_KEYS

// ---------------------------------------------------------------- a frame: one node
#define FRAME 3040
// the part a parent fills in. all a leaf ever needs
#define F_KEY 0
#define F_PKEY 8
#define F_NPK 16        // [2] u64, keys of white's and black's non pawns
#define F_CNT 32        // bytes: all pieces, white pawns, black pawns, white and black pieces without king
#define F_HALF 40       // u32
#define F_CAST 44       // u8
#define F_EP 45         // u8
#define F_CHECKED 46    // u8
#define F_MADE 47       // u8, is the board below this node's
#define F_LINE 48       // where its hash bucket is
#define F_DEXT 56       // u32
#define F_EXCL 60       // u32
#define F_SIDE 60       // u8, only the root's: who moves
// the board, once somebody needs it
#define F_BB 64         // [6] u64 by type, then white, black
#define F_WHITE 112
#define F_BLACK 120
#define F_SQ 128        // [64] u8
// worked out once per expansion
#define F_PA 192        // squares their pawns attack
#define F_MA 200        // their knights and bishops
#define F_RA 208        // their rooks
#define F_AT 216        // all of them
#define F_SL 224        // their bishops, rooks and queens
#define F_CS 232        // [6] u64, where each of our types gives check
#define F_DB 280        // ours that uncover a check when they leave
#define F_OCC 288
#define F_BASEKEY 296   // key with the side flipped and ep taken out
#define F_RIGHTS 304    // squares that change castling rights
#define F_KSQ 312       // u8
#define F_EKSQ 313      // u8
#define F_PIN 320
#define F_MASK 328
// what a search node keeps while it goes through its moves
#define F_ALPHA 336
#define F_BEST 340
#define F_DEPTH 344
#define F_I 348
#define F_EVAL 352
#define F_NULLOK 356
#define F_REDROW 360    // where this depth's reductions are
#define F_NODES0 368    // u64
#define F_US 376        // where our pieces are
// and a quiescence node, which can run on a search node's frame
#define F_QALPHA 384
#define F_QBEST 388
#define F_QI 392
#define F_QTTD 400      // u64, only the hash move of it counts
#define F_NDEF 408      // u32, how many moves are in F_DEFER
#define F_PHASE 412     // u32, how many of those are done again
// with a hash move the rest of the list waits until somebody asks for it
#define F_LATE 416      // u32, the hash move while there's no list yet, else 0
#define F_OLD 420       // u16 the killer, u16 the counter move when the list was due
#define F_LOG0 424      // u64, how many history changes there had been
#define LATE_DEPTH 7    // deeper nodes make their list at once, too much changes below them
#define F_NEXTI 416     // u32, the place of the move in F_NEXTW if it's sure to be searched
#define F_QNA 420       // u32, quiets tried by then
#define F_KEEPI 424     // u32
// the move loop
#define F_LIMIT 432     // u32 how many moves to look at
#define F_CAPS 436      // u32 captures and promotions not picked yet
#define F_SCAN 440      // u32 how far the list goes
#define F_QN 444        // u32 quiets tried
#define F_CN 448        // u32 captures tried
#define F_STATIC 452
#define F_RAW 456
#define F_IMP 460
#define F_TTD 464       // the hash entry's data, 0 if none
#define F_CUT 472
#define F_CUR 476       // the move being searched
#define F_AHEAD 476     // u32, 0 if the move now wasn't picked while its elder was being searched
#define F_CURSCORE 480
#define F_REDUCED 484
#define F_BEATS 488
#define F_BETA 492
#define F_OLDALPHA 496
#define F_RAISES 500
#define F_QLIMIT 504
#define F_HLIMIT 508
#define F_FBASE 512
#define F_RBASE 516
#define F_BESTMV 520
#define F_NEWD 524
#define F_THEM 528      // and theirs
#define F_NEXTW 540     // the move after this one if it's been picked already, else 0
#define F_CAPPOS 544    // [92] u8 list positions of the captures
#define F_NEXTS 636     // its score
#define F_WORDS 640     // [224] u32
#define F_KEYS 1536     // [264] i32
#define F_CTRIED 2592   // [96] u32
#define F_DEFER 2976    // [8] of move, u16 reduction, u16 depth: left for later, another thread was at it
#ifndef MAX_DEFER
#define MAX_DEFER 8
#endif
#define KEYGAP (F_KEYS - F_WORDS)
// scratch while the moves are made, nothing is tried yet
#define G_HIT 2592      // u64 squares a piece hits something bigger from
#define G_BIG 2600      // u64 those bigger pieces
#define G_M2 2608       // u64 landing here costs s2
#define G_M3 2616
#define G_M4 2624
#define G_S2 2632       // u32 scores when landing there
#define G_S3 2636
#define G_S4 2640
#define G_LIST 2648     // u64
#define G_CAPS 2656     // u64
#define G_LEFT 2664     // u64
#define G_FROM 2672     // u32
// a copy of the record of what's different for the side that moves, see gen.S
#define G_REC 2688
#define G_WORD G_REC
#define G_PUSH (G_REC + 4)
#define G_PUSH2 (G_REC + 8)
#define G_PROMO (G_REC + 12)
#define G_WEST (G_REC + 16)
#define G_EAST (G_REC + 20)
#define G_EPW (G_REC + 24)
#define G_OO (G_REC + 28)
#define G_OOO (G_REC + 32)
#define G_THEM6 (G_REC + 36)
#define G_ROL (G_REC + 40)
#define G_ROLT (G_REC + 44)
#define G_SIDE (G_REC + 48)
#define G_RIGHTS (G_REC + 52)
#define G_HOME (G_REC + 56)
#define G_REST (G_REC + 60)
#define G_LAST (G_REC + 64)
#define G_THIRD (G_REC + 72)

// ---------------------------------------------------------------- macros
// what the scores of a move list depend on besides the position, as it is now. uses rax, rcx, rdx
.macro LIST_DUE
    movzx   ecx, word ptr [rP + P_WORD - P_SIZE + 2]
    mov     rax, [rT + T_LEARNED]
    and     ecx, 1023
    movzx   edx, word ptr [rax + rcx * 2 + T_COUNTER]
    mov     eax, [rP + P_KILL]
    shl     edx, 16
    or      eax, edx
    mov     rcx, [rT + T_LOGN]
    mov     [rF + F_OLD], eax
    mov     [rF + F_LOG0], rcx
.endm
// d = s without its lowest bit. zf says if that was all
.macro BLSR d, s
#ifdef NOBMI
    mov     [rsp - 8], \s
    .ifnc \d,\s
    mov     \d, \s
    .endif
    dec     qword ptr [rsp - 8]
    and     \d, [rsp - 8]
#else
    blsr    \d, \s
#endif
.endm

// d = only the lowest bit of s
.macro BLSI d, s
#ifdef NOBMI
    mov     [rsp - 8], \s
    .ifnc \d,\s
    mov     \d, \s
    .endif
    neg     \d
    and     \d, [rsp - 8]
#else
    blsi    \d, \s
#endif
.endm

// d = b & ~a. d can't be b, or be used in b's address
.macro ANDN d, a, b
#ifdef NOBMI
    .ifnc \d,\a
    mov     \d, \a
    .endif
    not     \d
    and     \d, \b
#else
    andn    \d, \a, \b
#endif
.endm

// what a bishop (kind 0) or rook (kind 1) on sq (32 bit register) attacks. flags don't survive. out and t
// are 64 bit registers of their own, st is t's lower half
.macro SLIDER out, sq, occ, kind, t, st
    mov     \st, \sq
    shl     \st, 5
    SLIDER_AT \out, \occ, \kind, \t
.endm
// the same with sq * 32 in t already
#ifdef PEXT
// 210 KB of tables instead of 2.25 MB of which a few lines here and there get used: 16 bits a set, one for each
// square of the empty board's lines, and neighbours are sets that differ in the lowest squares
.macro SLIDER_AT out, occ, kind, t
#ifdef NOBMI
    push    \occ
    push    qword ptr [rT + \t + T_K + K_MAGIC + 2048 * \kind]
    call    soft_pext
    lea     rsp, [rsp + 8]
    pop     \out
#else
    pext    \out, \occ, [rT + \t + T_K + K_MAGIC + 2048 * \kind]
#endif
    add     \out, [rT + \t + T_K + K_MAGIC + 2048 * \kind + 16]
    movzx   \out, word ptr [\out * 2]
#ifdef NOBMI
    push    \out
    push    qword ptr [rT + \t + T_K + K_MAGIC + 2048 * \kind + 8]
    call    soft_pdep
    lea     rsp, [rsp + 8]
    pop     \out
#else
    pdep    \out, \out, [rT + \t + T_K + K_MAGIC + 2048 * \kind + 8]
#endif
.endm
#else
.macro SLIDER_AT out, occ, kind, t
    mov     \out, [rT + \t + T_K + K_MAGIC + 2048 * \kind]
    and     \out, \occ
    imul    \out, [rT + \t + T_K + K_MAGIC + 2048 * \kind + 8]
    mov     \t, [rT + \t + T_K + K_MAGIC + 2048 * \kind + 16]
    .if \kind
    shr     \out, 52
    .else
    shr     \out, 55
    .endif
    mov     \out, [\t + \out * 8]
.endm
#endif
