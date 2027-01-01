// The front end: what the gui says, the clock, the threads.

#include "defs.inc"

    .text

#define rE r14          // what all threads share, in everything here

// an ordinary c call wherever the stack is
.macro CCALL fn
    push    rbp
    mov     rbp, rsp
    and     rsp, -16
    call    C(\fn)
    mov     rsp, rbp
    pop     rbp
.endm

.macro ENTER size
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 8 + \size
    lea     rE, [rip + C(shared)]
.endm
.macro EXIT size
    add     rsp, 8 + \size
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.endm

// r = r * by / 100, whole numbers, all positive. uses rax, rcx, rdx
.macro PERCENT r64, r32, by
    mov     ecx, \by
    movsxd  rax, \r32
    movsxd  rcx, ecx
    imul    rax, rcx
    mov     ecx, 100
    cqo
    idiv    rcx
    mov     \r32, eax
.endm

// ---------------------------------------------------------------- text
// the text at rdx onto rdi. uses al
    .p2align 4
put_text:
1:  mov     al, [rdx]
    test    al, al
    jz      2f
    mov     [rdi], al
    inc     rdx
    inc     rdi
    jmp     1b
2:  ret

.macro TEXT label
    lea     rdx, [rip + \label]
    call    put_text
.endm

// rax as a number onto rdi. uses rcx, rdx, r8
    .p2align 4
put_signed:
    test    rax, rax
    jns     put_number
    mov     byte ptr [rdi], '-'
    inc     rdi
    neg     rax
put_number:
    sub     rsp, 24
    lea     r8, [rsp + 24]
    mov     ecx, 10
1:  xor     edx, edx
    div     rcx
    add     dl, '0'
    dec     r8
    mov     [r8], dl
    test    rax, rax
    jnz     1b
    lea     rcx, [rsp + 24]
2:  mov     al, [r8]
    mov     [rdi], al
    inc     r8
    inc     rdi
    cmp     r8, rcx
    jb      2b
    add     rsp, 24
    ret

// the move in ax onto rdi. uses rax, rcx
    .p2align 4
put_move:
    mov     ecx, eax
    shr     ecx, 6
    call    1f
    mov     ecx, eax
    call    1f
    shr     eax, 12
    and     eax, 15
    sub     eax, FL_PROMO
    js      2f
    lea     rcx, [rip + promo_letters]
    mov     al, [rcx + rax]
    mov     [rdi], al
    inc     rdi
2:  ret
1:  push    rax                     // the square in the low 6 bits of ecx
    mov     eax, ecx
    and     eax, 7
    shr     ecx, 3
    and     ecx, 7
    add     al, 'a'
    add     cl, '1'
    mov     [rdi], al
    mov     [rdi + 1], cl
    add     rdi, 2
    pop     rax
    ret

// the line from rsi to rdi, which has room for one more, out in one piece. uses everything a c call does
    .p2align 4
say:
    push    rbx
    push    r12
    mov     byte ptr [rdi], 10
    inc     rdi
    mov     rbx, rsi
    mov     r12, rdi
1:  mov     eax, 1
    xchg    eax, [rE + E_LOCK]
    test    eax, eax
    jz      2f
    pause
    jmp     1b
2:  mov     rdx, r12
    mov     rsi, rbx
    sub     rdx, rbx
    jle     3f
    mov     edi, 1
    CCALL   write
    test    rax, rax
    jle     3f
    add     rbx, rax
    jmp     2b
3:  mov     dword ptr [rE + E_LOCK], 0
    pop     r12
    pop     rbx
    ret

// say the text at rdx
    .p2align 4
say_text:
    sub     rsp, 520
    mov     rdi, rsp
    call    put_text
    mov     rsi, rsp
    call    say
    add     rsp, 520
    ret

.macro SAY label
    lea     rdx, [rip + \label]
    call    say_text
.endm

    RODATA
promo_letters:
    .ascii  "nbrq"
t_id:       .asciz  "id name Clever Girl 2.2\nid author Seth Kasmann\noption name Hash type spin default 256 min 1 max 4096\noption name Threads type spin default 1 min 1 max 64\noption name Move Overhead type spin default 10 min 0 max 5000\noption name SyzygyPath type string default <empty>\nuciok"
t_ready:    .asciz  "readyok"
t_bad_fen:  .asciz  "info string bad fen, position not changed"
t_no_room:  .asciz  "info string not enough memory"
t_depth:    .asciz  "info depth "
t_mate:     .asciz  " score mate "
t_cp:       .asciz  " score cp "
t_nodes:    .asciz  " nodes "
t_nps:      .asciz  " nps "
t_time:     .asciz  " time "
t_pv:       .asciz  " pv"
t_best:     .asciz  "bestmove "
t_none:     .asciz  "0000"
t_syzygy:   .asciz  "info string syzygy "
t_tables:   .asciz  " piece tables"
t_tb_cp:    .asciz  "info depth 1 score cp "
t_tb_pv:    .asciz  " nodes 0 tbhits 1 pv "
w_uci:      .asciz  "uci"
w_isready:  .asciz  "isready"
w_setoption: .asciz "setoption"
w_newgame:  .asciz  "ucinewgame"
w_position: .asciz  "position"
w_go:       .asciz  "go"
w_stop:     .asciz  "stop"
w_quit:     .asciz  "quit"
w_bench:    .asciz  "bench"
w_startpos: .asciz  "startpos"
w_fen:      .asciz  "fen"
w_name:     .asciz  "name"
w_value:    .asciz  "value"
w_hash:     .asciz  "Hash"
w_threads:  .asciz  "Threads"
w_move:     .asciz  "Move"
w_overhead: .asciz  "Overhead"
w_syzygy:   .asciz  "SyzygyPath"
w_wtime:    .asciz  "wtime"
w_btime:    .asciz  "btime"
w_winc:     .asciz  "winc"
w_binc:     .asciz  "binc"
w_movestogo: .asciz "movestogo"
w_movetime: .asciz  "movetime"
w_depth:    .asciz  "depth"
w_nodes:    .asciz  "nodes"
w_infinite: .asciz  "infinite"
start_fen:  .asciz  "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    .text

// ---------------------------------------------------------------- input
// the next line: rsi its start, with a zero at its end. cf if there are no more. uses everything a c call does
    .p2align 4
next_line:
    push    rbx
1:  mov     esi, [rE + E_INPOS]
    mov     ecx, [rE + E_INEND]
    lea     rbx, [rE + E_IN]
    mov     eax, esi
2:  cmp     eax, ecx
    jae     3f
    cmp     byte ptr [rbx + rax], 10
    je      5f
    inc     eax
    jmp     2b
3:  // only part of a line. to the front with it and get more
    xor     edx, edx
    sub     ecx, esi
    mov     [rE + E_INEND], ecx
    mov     dword ptr [rE + E_INPOS], 0
    lea     rdi, [rbx]
    add     rsi, rbx
    cld
    rep movsb
    mov     eax, [rE + E_INEND]
    mov     edx, 65535
    sub     edx, eax
    jnz     4f
    mov     dword ptr [rE + E_INEND], 0     // a line this long is no line
    jmp     3b
4:  lea     rsi, [rbx + rax]
    xor     edi, edi
    CCALL   read
    test    rax, rax
    jle     6f
    add     [rE + E_INEND], eax
    jmp     1b
5:  mov     byte ptr [rbx + rax], 0
    inc     eax
    mov     [rE + E_INPOS], eax
    add     rsi, rbx
    pop     rbx
    clc
    ret
6:  // the end. what's left without a line end is the last line
    mov     eax, [rE + E_INEND]
    test    eax, eax
    jz      7f
    mov     byte ptr [rbx + rax], 0
    mov     dword ptr [rE + E_INEND], 0
    mov     rsi, rbx
    pop     rbx
    clc
    ret
7:  pop     rbx
    stc
    ret

// the next word from rsi on: r8 its start, r9d its length, 0 at the end. rsi moves past it. uses al
    .p2align 4
next_word:
    xor     r9d, r9d
1:  mov     al, [rsi]
    test    al, al
    jz      3f
    inc     rsi
    cmp     al, ' '
    jbe     1b
    lea     r8, [rsi - 1]
    inc     r9d
2:  mov     al, [rsi]
    cmp     al, ' '
    jbe     3f
    inc     rsi
    inc     r9d
    jmp     2b
3:  ret

// zf if the word at r8, r9d is the text at rdx. uses eax, ecx
    .p2align 4
same_word:
    xor     ecx, ecx
1:  mov     al, [rdx + rcx]
    cmp     ecx, r9d
    je      2f
    cmp     al, [r8 + rcx]
    jne     3f
    inc     ecx
    jmp     1b
2:  test    al, al
3:  ret

.macro ON word, label
    lea     rdx, [rip + \word]
    call    same_word
    je      \label
.endm

// the next word as a number in rax, 0 if it isn't one. uses rcx, r8 to r10
    .p2align 4
next_number:
    call    next_word
    xor     eax, eax
    test    r9d, r9d
    jz      4f
    xor     r10d, r10d
    cmp     byte ptr [r8], '-'
    jne     1f
    inc     r10d
    inc     r8
1:  movzx   ecx, byte ptr [r8]
    sub     ecx, '0'
    cmp     ecx, 9
    ja      3f
    imul    rax, rax, 10
    add     rax, rcx
    inc     r8
    bt      rax, 50
    jnc     1b
3:  test    r10d, r10d
    jz      4f
    neg     rax
4:  ret

// ---------------------------------------------------------------- the search
// the shared position and game into the thread at rdi: its first frame, keys, hash table and age. keeps rdi
    .p2align 4
set_root:
    lea     rdx, [rdi + T_FRAMES + FRAME]
    xor     ecx, ecx
1:  vmovdqu ymm0, [rE + rcx + E_ROOT]
    vmovdqu [rdx + rcx], ymm0
    add     ecx, 32
    cmp     ecx, 192
    jb      1b
    vzeroupper
    mov     rax, [rE + E_HASHBASE]
    mov     rcx, [rE + E_HASHMASK]
    mov     r8d, [rE + E_AGE]
    mov     [rdi + T_TTBASE], rax
    mov     r9d, [rE + E_THREADS]
    dec     r9d
    mov     [rdi + T_SMP], r9d
    mov     [rdi + T_TTMASK], rcx
    mov     [rdi + T_AGE], r8d
    mov     r8d, [rE + E_MEN]
    mov     [rdi + T_MEN], r8d
    and     rcx, [rdx + F_KEY]
#ifdef EVALS_APART
    mov     r9, [rE + E_EVALBASE]
    mov     [rdi + T_EVALBASE], r9
    shl     rcx, 4
#else
    shl     rcx, 5
#endif
    add     rax, rcx
    mov     [rdx + F_LINE], rax
    // the root's key is number 512, the game so far in front of it. nothing before that can match
    mov     ecx, [rE + E_KEYN]
    mov     edx, 512
2:  xor     eax, eax
    sub     ecx, 1
    js      3f
    mov     rax, [rE + rcx * 8 + E_KEYS]
3:  mov     [rdi + rdx * 8 + T_KEYS], rax
    sub     edx, 1
    jns     2b
    ret

// nodes of all threads in rax. uses rcx, rdx, r8
    .p2align 4
all_nodes:
    xor     eax, eax
    xor     ecx, ecx
1:  mov     rdx, [rE + rcx * 8 + E_POOL]
    add     rax, [rdx + T_TOTAL]
    mov     r8d, TICK
    sub     r8d, [rdx + T_LEFT]
    add     rax, r8
    inc     ecx
    cmp     ecx, [rE + E_THREADS]
    jb      1b
    ret

// milliseconds since the search started in rax. uses what a c call does
    .p2align 4
elapsed:
    call    clock_ns
    sub     rax, [rE + E_START]
    mov     ecx, 1000000
    xor     edx, edx
    div     rcx
    ret

// report(rdi = thread, esi = depth, edx = score): the main thread finished a depth. eax = 1 to stop there
    .p2align 4
report:
    ENTER   1024
    mov     r12, rdi
    mov     r13d, esi
    mov     r15d, edx
    mov     [rE + E_SCORE], edx
    mov     [rE + E_DONE], esi
    movzx   eax, word ptr [r12 + T_PV]
    mov     ecx, [rE + E_STABLE]
    xor     edx, edx
    mov     r8d, 4
    inc     ecx
    cmp     ecx, r8d
    cmovg   ecx, r8d
    cmp     eax, [rE + E_BEST]
    cmovne  ecx, edx
    mov     [rE + E_STABLE], ecx
    mov     [rE + E_BEST], eax
    cmp     dword ptr [rE + E_SILENT], 0
    jne     4f

    // info depth .. score .. nodes .. nps .. time .. pv ..
    call    elapsed
    mov     rbx, rax
    mov     rdi, rsp
    TEXT    t_depth
    mov     eax, r13d
    call    put_number
    movsxd  rax, r15d
    lea     ecx, [r15 + MATE_BOUND - 1]
    cmp     ecx, 2 * (MATE_BOUND - 1)
    jbe     1f
    // moves to mate, not plies
    TEXT    t_mate
    mov     eax, r15d
    mov     ecx, r15d
    neg     ecx
    cmovs   ecx, eax
    mov     eax, MATE + 1
    sub     eax, ecx
    shr     eax, 1
    mov     ecx, eax
    neg     ecx
    test    r15d, r15d
    cmovs   eax, ecx
    cdqe
    call    put_signed
    jmp     2f
1:  TEXT    t_cp
    // search units are about 2.5 times the usual ones, print so +1.00 wins half the games
    lea     eax, [r15 + r15]
    cdq
    mov     ecx, 5
    idiv    ecx
    cdqe
    call    put_signed
2:  TEXT    t_nodes
    call    all_nodes
    push    rax
    call    put_number
    TEXT    t_nps
    pop     rax
    imul    rax, rax, 1000
    mov     ecx, 1
    test    rbx, rbx
    cmovnz  rcx, rbx
    xor     edx, edx
    div     rcx
    call    put_number
    TEXT    t_time
    mov     rax, rbx
    call    put_number
    TEXT    t_pv
    xor     ebx, ebx
3:  cmp     bl, [r12 + T_PVLEN]
    jae     5f
    mov     byte ptr [rdi], ' '
    inc     rdi
    movzx   eax, word ptr [r12 + rbx * 2 + T_PV]
    call    put_move
    inc     ebx
    jmp     3b
5:  mov     rsi, rsp
    call    say

4:  // in a normal clock game spend less time when the best move keeps coming back the same, more when it just
    // changed
    mov     ebx, [rE + E_SOFT]
    cmp     dword ptr [rE + E_CLOCK], 0
    je      7f
    cmp     dword ptr [rE + E_MOVETIME], 0
    jne     7f
    imul    r8d, [rE + E_STABLE], -24
    add     r8d, 168
    PERCENT rbx, ebx, r8d
    cmp     r13d, 6
    jl      7f
    // longer when the score just dropped, up to half more
    mov     r8d, [rE + E_LAST]
    sub     r8d, r15d
    jle     6f
    mov     eax, 100
    cmp     r8d, eax
    cmovg   r8d, eax
    shr     r8d, 1
    add     r8d, 100
    PERCENT rbx, ebx, r8d
6:  // the less of the search went into the best move the closer the call
    mov     r9, [r12 + T_TOTAL]
    mov     eax, [r12 + T_LEFT]
    add     r9, TICK
    sub     r9, rax
    jz      7f
    mov     ecx, [rE + E_BEST]
    and     ecx, 0xfff
    imul    rax, [r12 + rcx * 8 + T_ROOTN], 100
    xor     edx, edx
    div     r9
    mov     ecx, 144
    sub     ecx, eax
    movsxd  rcx, ecx
    movsxd  rax, ebx
    imul    rax, rcx
    imul    rax, rax, 136
    mov     ecx, 10000
    cqo
    idiv    rcx
    mov     ebx, eax
7:  mov     [rE + E_LAST], r15d
    // the next depth usually takes longer than all the ones before it together
    xor     r12d, r12d
    cmp     dword ptr [rE + E_SOFT], 0
    jle     8f
    mov     r8d, 85
    PERCENT rbx, ebx, r8d
    call    elapsed
    movsxd  rbx, ebx
    cmp     rax, rbx
    setge   r12b
8:  mov     eax, r12d
    EXIT    1024

// how long this move may take: E_SOFT to aim for and E_HARD never to pass, in ms, 0 for no limit
    .p2align 4
time_limits:
    xor     r8d, r8d                // soft
    xor     r9d, r9d                // hard
    mov     eax, [rE + E_MOVETIME]
    test    eax, eax
    jle     1f
    // the gui's lag comes out of this too, same as with a clock
    mov     ecx, 1
    sub     eax, [rE + E_OVERHEAD]
    cmp     eax, ecx
    cmovl   eax, ecx
    mov     r8d, eax
    mov     r9d, eax
    jmp     3f
1:  cmp     dword ptr [rE + E_CLOCK], 0
    je      3f
    // guis can send 0 or less when the clock is about to run out
    mov     ecx, [rE + E_SIDE]
    mov     r10d, [rE + rcx * 4 + E_TIME]
    mov     r11d, [rE + rcx * 4 + E_INC]
    sub     r10d, [rE + E_OVERHEAD]
    mov     eax, 1
    cmp     r10d, eax
    cmovl   r10d, eax
    mov     edx, [rE + E_MOVESTOGO]
    mov     ecx, 19
    test    edx, edx
    cmovg   ecx, edx
    shl     ecx, 2
    test    edx, edx
    jnz     2f
    // a smaller share of the clock per move before move 18, a larger one after
    mov     eax, 18
    sub     eax, [rE + E_FULLMOVE]
    mov     edx, -6
    cmp     eax, edx
    cmovl   eax, edx
    mov     edx, 8
    cmp     eax, edx
    cmovg   eax, edx
    add     ecx, eax
2:  movsxd  rax, r10d
    shl     rax, 2
    movsxd  rcx, ecx
    cqo
    idiv    rcx
    mov     r8d, eax
    // most of the increment goes into the move
    PERCENT r11, r11d, 85
    add     r8d, r11d
    mov     r9d, r10d
    shr     r9d, 1
    movsxd  rax, r8d
    shl     rax, 2
    movsxd  rcx, r9d
    cmp     rax, rcx
    cmovl   r9d, eax
    cmp     r8d, r9d
    cmovg   r8d, r9d
    mov     eax, 1
    test    r8d, r8d
    cmovle  r8d, eax
    test    r9d, r9d
    cmovle  r9d, eax
3:  mov     [rE + E_SOFT], r8d
    mov     [rE + E_HARD], r9d
    ret

// helper(rdi = thread): searches along until the main thread is done
    .p2align 4
helper:
    sub     rsp, 8
    lea     rcx, [rip + C(shared)]
    mov     edx, [rcx + E_DEPTH]
    call    C(think)
    xor     eax, eax
    add     rsp, 8
    ret

// search(): the shared position, as go said, and says the move unless it's a silent one. runs on its own thread
    .p2align 4
    .globl  C(search_shared)
C(search_shared):
    ENTER   1024
    call    clock_ns
    mov     [rE + E_START], rax
    call    time_limits
    mov     r12, [rE + E_POOL]
    xor     eax, eax
    mov     ecx, [rE + E_HARD]
    test    ecx, ecx
    jle     1f
    imul    rax, rcx, 1000000
    add     rax, [rE + E_START]
1:  mov     [r12 + T_DEADLINE], rax
    mov     rax, [rE + E_NODES]
    mov     [r12 + T_NODELIMIT], rax
    lea     rax, [rip + report]
    mov     [r12 + T_REPORT], rax
    mov     eax, [rE + E_AGE]
    inc     eax
    and     eax, 255
    mov     [rE + E_AGE], eax
    mov     eax, [rE + E_DEPTH]
    mov     ecx, MAX_PLY - 1
    test    eax, eax
    cmovle  eax, ecx
    cmp     eax, ecx
    cmovg   eax, ecx
    mov     [rE + E_DEPTH], eax
    mov     dword ptr [rE + E_STOPALL], 0
    mov     dword ptr [rE + E_DONE], 0
    mov     dword ptr [rE + E_STABLE], 0
    mov     dword ptr [rE + E_LAST], 0
    xor     r13d, r13d
2:  mov     rdi, [rE + r13 * 8 + E_POOL]
    call    set_root
    mov     dword ptr [rdi + T_LEFT], TICK
    mov     qword ptr [rdi + T_TOTAL], 0
    inc     r13d
    cmp     r13d, [rE + E_THREADS]
    jb      2b

    // any legal move will do in case we're stopped before the first depth is done
    mov     rdi, r12
    call    root_moves
    xor     ecx, ecx
    test    eax, eax
    jz      6f
    movzx   ecx, word ptr [r12 + T_FRAMES + FRAME + F_WORDS]
6:  mov     [rE + E_BEST], ecx
    mov     dword ptr [rE + E_KEEPN], 0
    mov     [rsp], eax
    test    eax, eax
    jz      5f                      // mate or stalemate, nothing to search
    call    ask_root
    jc      5f                      // the tablebases have the move

    mov     r13d, 1
3:  cmp     r13d, [rE + E_THREADS]
    jae     4f
    lea     rdi, [rE + r13 * 8 + E_TIDS]
    mov     qword ptr [rdi], 0
    xor     esi, esi
    lea     rdx, [rip + helper]
    mov     rcx, [rE + r13 * 8 + E_POOL]
    CCALL   pthread_create
    test    eax, eax
    jz      7f
    mov     qword ptr [rE + r13 * 8 + E_TIDS], 0
7:  inc     r13d
    jmp     3b
4:  mov     rdi, r12
    mov     edx, [rE + E_DEPTH]
    call    C(think)
5:  // with go infinite the gui expects the move only after it says stop
    cmp     dword ptr [rE + E_INFINITE], 0
    je      8f
    cmp     dword ptr [rE + E_STOPREQ], 0
    jne     8f
    mov     edi, 1000
    CCALL   usleep
    jmp     5b
8:  mov     dword ptr [rE + E_STOPALL], 1
    cmp     dword ptr [rsp], 0
    je      11f
    mov     r13d, 1
9:  cmp     r13d, [rE + E_THREADS]
    jae     11f
    mov     rdi, [rE + r13 * 8 + E_TIDS]
    inc     r13d
    test    rdi, rdi
    jz      9b
    xor     esi, esi
    CCALL   pthread_join
    jmp     9b
11: cmp     dword ptr [rE + E_SILENT], 0
    jne     13f
    mov     rdi, rsp
    TEXT    t_best
    mov     eax, [rE + E_BEST]
    test    eax, eax
    jz      12f
    call    put_move
    jmp     14f
12: TEXT    t_none
14: mov     rsi, rsp
    call    say
13: xor     eax, eax
    EXIT    1024

// what the tablebases say about the root of the thread at r12, its moves are listed. won or lost: E_BEST is the move
// that gets there before the fifty moves run out, it's said unless the search is silent, and cf. nothing gets searched
// then, so the caller's count of moves becomes 0. a draw: E_KEEP has the moves that hold it, only those are searched
    .p2align 4
ask_root:
    push    rbx
    push    r13
    push    r15
    sub     rsp, 512
    lea     r13, [r12 + T_FRAMES + FRAME]
    movzx   eax, byte ptr [r13 + F_CNT]
    cmp     eax, [rE + E_MEN]
    ja      9f
    cmp     byte ptr [r13 + F_CAST], 0
    jne     9f
    lea     rdi, [r13 + F_BB]
    movzx   esi, byte ptr [r13 + F_SIDE]
    xor     esi, 1
    movzx   edx, byte ptr [r13 + F_EP]
    mov     ecx, [r13 + F_HALF]
    mov     r8, rsp
    CCALL   tb_root
    cmp     eax, -2
    je      9f
    mov     r15d, eax
    // the ones of ours that are among theirs. anything but a promotion goes by its squares alone
    xor     ebx, ebx                // how many
    xor     ecx, ecx
    mov     r8d, [r13 + F_LIMIT]
1:  movzx   eax, word ptr [r13 + rcx * 4 + F_WORDS]
    mov     edx, eax
    cmp     eax, FL_PROMO << 12
    jae     2f
    and     edx, 0xfff
2:  mov     r9, rsp
3:  movzx   r10d, word ptr [r9]
    add     r9, 2
    test    r10d, r10d
    jz      5f
    cmp     r10d, edx
    jne     3b
    test    ebx, ebx
    jnz     4f
    mov     [rE + E_BEST], eax
4:  mov     [rE + rbx * 2 + E_KEEP], ax
    inc     ebx
5:  inc     ecx
    cmp     ecx, r8d
    jb      1b
    test    ebx, ebx
    jz      9f
    cmp     r15d, 2
    jne     6f
    mov     [rE + E_KEEPN], ebx
    jmp     9f
6:  mov     dword ptr [rsp + 512 + 32], 0
    cmp     dword ptr [rE + E_SILENT], 0
    jne     8f
    mov     rdi, rsp
    TEXT    t_tb_cp
    movsxd  rax, r15d
    imul    rax, rax, MATE_BOUND - MAX_PLY
    call    put_signed
    TEXT    t_tb_pv
    mov     eax, [rE + E_BEST]
    call    put_move
    mov     rsi, rsp
    call    say
8:  add     rsp, 512
    pop     r15
    pop     r13
    pop     rbx
    stc
    ret
9:  add     rsp, 512
    pop     r15
    pop     r13
    pop     rbx
    clc
    ret

// ends a search that's running
    .p2align 4
stop_search:
    mov     dword ptr [rE + E_STOPREQ], 1
    cmp     dword ptr [rE + E_SEARCHING], 0
    je      1f
    mov     dword ptr [rE + E_SEARCHING], 0
    mov     rdi, [rE + E_SEARCHER]
    xor     esi, esi
    CCALL   pthread_join
1:  ret

// ---------------------------------------------------------------- tables
// set_hash(esi = MB). a size the machine can't give is halved until it fits
    .p2align 4
    .globl  set_hash
set_hash:
    push    rbx
    push    r12
    mov     r12d, esi
    mov     rdi, [rE + E_HASHBASE]
    test    rdi, rdi
    jz      1f
    mov     rsi, [rE + E_HASHBYTES]
    CCALL   munmap
1:  bsr     r12d, r12d              // power of two below
#ifdef EVALS_APART
    cmp     qword ptr [rE + E_EVALBASE], 0
    jne     2f
    mov     edi, EVAL_SLOTS * 8
    CCALL   big_table
    mov     [rE + E_EVALBASE], rax
#endif
2:  mov     ecx, r12d
#ifdef EVALS_APART
    mov     ebx, 1 << 20
#else
    mov     ebx, 2 << 20
#endif
    shl     rbx, cl
    mov     rdi, rbx
    CCALL   big_table
    test    rax, rax
    jnz     3f
    dec     r12d
    jns     2b
    xor     ebx, ebx
3:  mov     [rE + E_HASHBASE], rax
    mov     [rE + E_HASHBYTES], rbx
    mov     ecx, r12d
    mov     eax, 1 << 16            // entries in a MB
    shl     rax, cl
    sub     rax, 4
    mov     [rE + E_HASHMASK], rax
    pop     r12
    pop     rbx
    ret

// set_threads(esi = count)
    .p2align 4
    .globl  set_threads
set_threads:
    push    rbx
    push    r12
    mov     eax, 1
    mov     ecx, MAX_THREADS
    cmp     esi, eax
    cmovl   esi, eax
    cmp     esi, ecx
    cmovg   esi, ecx
    mov     r12d, esi
    mov     ebx, [rE + E_THREADS]
1:  cmp     ebx, r12d
    jae     3f
    // one more, with nothing learned yet
    mov     rdi, [rE + rbx * 8 + E_POOL]
    test    rdi, rdi
    jnz     2f
    CCALL   new_thread
    test    rax, rax
    jz      4f
    mov     [rE + rbx * 8 + E_POOL], rax
    mov     [rax + T_ID], ebx
    mov     rcx, [rE + E_POOL]      // they all learn into the first one's tables
    mov     [rax + T_LEARNED], rcx
    inc     ebx
    jmp     1b
2:  call    forget
    inc     ebx
    jmp     1b
3:  mov     [rE + E_THREADS], r12d
    pop     r12
    pop     rbx
    ret
4:  // no room for more
    mov     [rE + E_THREADS], ebx
    SAY     t_no_room
    pop     r12
    pop     rbx
    ret

// everything the thread at rdi has learned. uses rax, rcx, rdi
    .p2align 4
forget:
    push    rdi
    add     rdi, T_HIST
    mov     ecx, (T_MEMO - T_HIST) / 8
    xor     eax, eax
    cld
    rep stosq
    pop     rdi
    add     rdi, T_COUNTER
    mov     ecx, 770 / 2
    rep stosd
    ret

// a new game: empty hash table, nothing learned
    .p2align 4
    .globl  forget_all
forget_all:
    push    rbx
    mov     rdi, [rE + E_HASHBASE]
    mov     rcx, [rE + E_HASHBYTES]
    shr     rcx, 3
    xor     eax, eax
    cld
    rep stosq
    xor     ebx, ebx
1:  mov     rdi, [rE + rbx * 8 + E_POOL]
    call    forget
    inc     ebx
    cmp     ebx, [rE + E_THREADS]
    jb      1b
    pop     rbx
    ret

// ---------------------------------------------------------------- positions
// the position in the fen at rsi, if it's one we can search. eax = 0 if not, rsi past it
    .p2align 4
    .globl  set_position
set_position:
    mov     rdi, [rE + E_POOL]
    CCALL   set_fen
    test    eax, eax
    jz      1f
    mov     dword ptr [rE + E_KEYN], 0
    call    keep_position
    mov     eax, 1
1:  ret

// the position in the first frame becomes the one to search, and one more of the game. uses rax, rcx, rdx
    .p2align 4
keep_position:
    mov     rdx, [rE + E_POOL]
    lea     rdx, [rdx + T_FRAMES + FRAME]
    xor     ecx, ecx
1:  mov     rax, [rdx + rcx]
    mov     [rE + rcx + E_ROOT], rax
    add     ecx, 8
    cmp     ecx, 192
    jb      1b
    mov     ecx, [rE + E_KEYN]
    cmp     ecx, 1024
    jb      3f
    // a long game: the older half can't matter any more
    xor     ecx, ecx
2:  mov     rax, [rE + rcx * 8 + E_KEYS + 512 * 8]
    mov     [rE + rcx * 8 + E_KEYS], rax
    inc     ecx
    cmp     ecx, 512
    jb      2b
3:  mov     rax, [rdx + F_KEY]
    mov     [rE + rcx * 8 + E_KEYS], rax
    inc     ecx
    mov     [rE + E_KEYN], ecx
    ret

// position startpos|fen .. moves ..
    .p2align 4
do_position:
    push    rbx
    push    r12
    call    next_word
    ON      w_fen, 2f
    ON      w_startpos, 1f
    jmp     9f
1:  push    rsi
    lea     rsi, [rip + start_fen]
    call    set_position
    pop     rsi
    jmp     3f
2:  call    set_position
    test    eax, eax
    jz      9f
3:  mov     rbx, rsi
    call    next_word               // "moves"
    mov     rbx, rsi
4:  // each move has to be one of the legal ones, that's where its flag comes from
    mov     rsi, rbx
    call    next_word
    mov     rbx, rsi
    cmp     r9d, 4
    jb      8f
    movzx   eax, byte ptr [r8]
    movzx   ecx, byte ptr [r8 + 1]
    lea     eax, [rax + rcx * 8 - 'a' - '1' * 8]
    movzx   ecx, byte ptr [r8 + 2]
    movzx   edx, byte ptr [r8 + 3]
    lea     ecx, [rcx + rdx * 8 - 'a' - '1' * 8]
    cmp     eax, 63
    ja      8f
    cmp     ecx, 63
    ja      8f
    shl     eax, 6
    or      eax, ecx
    mov     r12d, eax               // from and to
    cmp     r9d, 5
    jb      6f
    movzx   eax, byte ptr [r8 + 4]
    lea     rcx, [rip + promo_letters]
    mov     edx, FL_PROMO << 12
5:  cmp     al, [rcx]
    je      7f
    inc     rcx
    add     edx, 1 << 12
    cmp     edx, (FL_PROMO + 4) << 12
    jb      5b
    jmp     8f
7:  or      r12d, edx
6:  mov     rdi, [rE + E_POOL]
    call    root_moves
    mov     rdx, [rE + E_POOL]
    lea     rdx, [rdx + T_FRAMES + FRAME + F_WORDS]
    test    eax, eax
    jz      8f
10: movzx   ecx, word ptr [rdx]
    cmp     ecx, 0x4000             // anything but a promotion goes by its squares alone
    jae     11f
    and     ecx, 0xfff
11: cmp     ecx, r12d
    je      12f
    add     rdx, 4
    dec     eax
    jnz     10b
    jmp     8f
12: mov     rdi, [rE + E_POOL]
    movzx   esi, word ptr [rdx]
    CCALL   play_move
    call    keep_position
    jmp     4b
9:  SAY     t_bad_fen
8:  pop     r12
    pop     rbx
    ret

// go ..
    .p2align 4
do_go:
    push    rbx
    lea     rdi, [rE + E_TIME]
    mov     ecx, (E_SOFT - E_TIME) / 4
    xor     eax, eax
    cld
    rep stosd
1:  call    next_word
    test    r9d, r9d
    jz      9f
    ON      w_infinite, 8f
    // the rest have a number: rbx where it goes, and whether that means there's a clock
    lea     rbx, [rE + E_TIME]
    ON      w_wtime, 2f
    lea     rbx, [rE + E_TIME + 4]
    ON      w_btime, 2f
    lea     rbx, [rE + E_INC]
    ON      w_winc, 3f
    lea     rbx, [rE + E_INC + 4]
    ON      w_binc, 3f
    lea     rbx, [rE + E_MOVESTOGO]
    ON      w_movestogo, 3f
    lea     rbx, [rE + E_MOVETIME]
    ON      w_movetime, 3f
    lea     rbx, [rE + E_DEPTH]
    ON      w_depth, 3f
    ON      w_nodes, 4f
    jmp     1b
2:  mov     dword ptr [rE + E_CLOCK], 1
3:  call    next_number
    mov     ecx, 0x7fffffff
    cmp     rax, rcx
    cmovg   rax, rcx
    mov     rcx, -0x7fffffff
    cmp     rax, rcx
    cmovl   rax, rcx
    mov     [rbx], eax
    jmp     1b
4:  call    next_number
    xor     ecx, ecx
    test    rax, rax
    cmovs   rax, rcx
    mov     [rE + E_NODES], rax
    jmp     1b
8:  mov     dword ptr [rE + E_INFINITE], 1
    jmp     1b
9:  mov     dword ptr [rE + E_STOPREQ], 0
    lea     rdi, [rE + E_SEARCHER]
    xor     esi, esi
    lea     rdx, [rip + C(search_shared)]
    xor     ecx, ecx
    CCALL   pthread_create
    test    eax, eax
    jnz     10f
    mov     dword ptr [rE + E_SEARCHING], 1
    pop     rbx
    ret
10: // no thread to be had, search on this one so the gui still gets its move
    CCALL   search_shared
    pop     rbx
    ret

// setoption name .. value ..
    .p2align 4
do_option:
    push    rbx
    call    next_word               // "name"
    call    next_word
    mov     ebx, 1
    ON      w_hash, 1f
    mov     ebx, 2
    ON      w_threads, 1f
    mov     ebx, 3
    ON      w_move, 1f
    mov     ebx, 4
    ON      w_syzygy, 1f
    jmp     9f
1:  call    next_word
    test    r9d, r9d
    jz      9f
    ON      w_value, 2f
    jmp     1b
2:  cmp     ebx, 4
    je      7f
    call    next_number
    mov     ecx, 5000
    test    rax, rax
    js      3f
    cmp     rax, 1 << 20
    jbe     4f
    mov     eax, 1 << 20
    jmp     4f
3:  xor     eax, eax
4:  cmp     ebx, 2
    je      5f
    ja      6f
    test    eax, eax
    jz      9f
    mov     esi, eax
    mov     [rE + E_HASHMB], eax
    call    set_hash
    jmp     9f
5:  mov     esi, eax
    call    set_threads
    jmp     9f
6:  cmp     eax, ecx
    cmova   eax, ecx
    mov     [rE + E_OVERHEAD], eax
9:  pop     rbx
    ret
7:  // the rest of the line is the path, blanks inside belong to it
    movzx   eax, byte ptr [rsi]
    test    eax, eax
    jz      10f
    cmp     eax, ' '
    ja      10f
    inc     rsi
    jmp     7b
10: mov     rdi, rsi
    mov     rdx, rsi                // behind the last that isn't blank
11: movzx   eax, byte ptr [rsi]
    test    eax, eax
    jz      12f
    inc     rsi
    cmp     eax, ' '
    cmova   rdx, rsi
    jmp     11b
12: mov     byte ptr [rdx], 0
    CCALL   tb_load
    mov     [rE + E_MEN], eax
    mov     ebx, eax
    sub     rsp, 128
    mov     rdi, rsp
    TEXT    t_syzygy
    mov     eax, ebx
    call    put_number
    TEXT    t_tables
    mov     rsi, rsp
    call    say
    add     rsp, 128
    pop     rbx
    ret

// uci_loop(): until quit or the end of the input
    .p2align 4
    .globl  C(uci_loop)
C(uci_loop):
    ENTER   0
    mov     dword ptr [rE + E_OVERHEAD], 10
    mov     dword ptr [rE + E_HASHMB], 256
    mov     esi, 256
    call    set_hash
    mov     esi, 1
    call    set_threads
    lea     rsi, [rip + start_fen]
    call    set_position
1:  call    next_line
    jc      9f
    call    next_word
    test    r9d, r9d
    jz      1b
    ON      w_isready, 2f
    ON      w_uci, 3f
    ON      w_go, 4f
    ON      w_position, 5f
    ON      w_stop, 6f
    ON      w_newgame, 7f
    ON      w_setoption, 8f
    ON      w_bench, 10f
    ON      w_quit, 9f
    jmp     1b
2:  SAY     t_ready
    jmp     1b
3:  SAY     t_id
    jmp     1b
4:  push    rsi
    call    stop_search
    pop     rsi
    call    do_go
    jmp     1b
5:  push    rsi
    call    stop_search
    pop     rsi
    call    do_position
    jmp     1b
6:  call    stop_search
    jmp     1b
7:  call    stop_search
    call    forget_all
    lea     rsi, [rip + start_fen]
    call    set_position
    jmp     1b
8:  push    rsi
    call    stop_search
    pop     rsi
    call    do_option
    jmp     1b
10: call    stop_search
    mov     edi, 16
    mov     esi, 11
    mov     edx, [rE + E_THREADS]
    call    bench
    mov     esi, [rE + E_HASHMB]
    call    set_hash
    lea     rsi, [rip + start_fen]
    call    set_position
    jmp     1b
9:  call    stop_search
    EXIT    0

// ---------------------------------------------------------------- bench
    RODATA
bench_fens:
    .asciz  "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    .asciz  "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"
    .asciz  "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1"
    .asciz  "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1"
    .asciz  "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8"
    .asciz  "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10"
    .asciz  "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3"
    .asciz  "r1bq1rk1/pp2bppp/2n1pn2/3p4/2PP4/2N1PN2/PP3PPP/R2QKB1R w KQ - 0 8"
    .asciz  "r3r1k1/1pq2ppp/p1pb4/3n4/3P4/2N1B3/PPQ2PPP/R4RK1 w - - 0 16"
    .asciz  "2r3k1/pp3ppp/4p3/3pP3/3P4/P4N2/1P3PPP/2R3K1 w - - 0 25"
    .asciz  "6k1/6p1/8/6KQ/1r6/q2b4/8/8 w - - 0 1"
    .asciz  "8/5pk1/6p1/7p/7P/6P1/5PK1/8 w - - 0 50"
    .asciz  "8/8/4kpp1/3p4/p2P3P/P3K1P1/8/8 w - - 0 1"
    .asciz  "4k3/8/8/8/8/8/4P3/4K3 w - - 0 1"
    .byte   0
    .text

// bench(edi = hash MB, esi = depth, edx = threads): the original's positions, from nothing
    .p2align 4
    .globl  bench
bench:
    push    rbx
    push    r12
    push    r13
    push    r15
    sub     rsp, 520
    mov     ebx, esi
    mov     r12d, edx
    mov     esi, edi
    call    set_hash
    mov     esi, r12d
    call    set_threads
    call    forget_all              // touches all of it too, before the clock starts
    lea     r12, [rip + bench_fens]
    xor     r13d, r13d              // nodes
    call    clock_ns
    mov     r15, rax
1:  mov     rsi, r12
    call    set_position
    lea     rdi, [rE + E_TIME]
    mov     ecx, (E_SOFT - E_TIME) / 4
    xor     eax, eax
    cld
    rep stosd
    mov     [rE + E_DEPTH], ebx
    mov     dword ptr [rE + E_SILENT], 1
    mov     dword ptr [rE + E_STOPREQ], 0
    CCALL   search_shared
    call    all_nodes
    add     r13, rax
2:  inc     r12                     // next string
    cmp     byte ptr [r12 - 1], 0
    jne     2b
    cmp     byte ptr [r12], 0
    jne     1b
    call    clock_ns
    sub     rax, r15
    mov     r15, rax
    mov     rdi, rsp
    mov     rax, r13
    call    put_number
    TEXT    t_nodes
    imul    rax, r13, 1000000
    imul    rax, rax, 1000          // nodes in a bench times 1e9 fits
    xor     edx, edx
    div     r15
    call    put_number
    TEXT    t_nps
    dec     rdi
    mov     rsi, rsp
    call    say
    mov     dword ptr [rE + E_SILENT], 0
    add     rsp, 520
    pop     r15
    pop     r13
    pop     r12
    pop     rbx
    ret
