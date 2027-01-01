// what the assembly asks of the system, on windows. it hands over its arguments the way every other system
// wants them, so these take them like that
#include <stdint.h>
#include <stdlib.h>
#include <windows.h>

#define FROM_ASM __attribute__((sysv_abi))

// 2 MB pages, only for an account with the "lock pages in memory" right and only after the process has switched it
// on. null when windows won't, which is the usual case
static void* big_pages(size_t size)
{
    size_t page = GetLargePageMinimum();
    HANDLE token;
    void* table = NULL;
    TOKEN_PRIVILEGES rights;
    if (page == 0 || !OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token))
    {
        return NULL;
    }
    rights.PrivilegeCount = 1;
    rights.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;

    // adjusting succeeds even when the account doesn't have the right, the last error tells
    if (LookupPrivilegeValueA(NULL, "SeLockMemoryPrivilege", &rights.Privileges[0].Luid)
        && AdjustTokenPrivileges(token, FALSE, &rights, 0, NULL, NULL)
        && GetLastError() == ERROR_SUCCESS)
    {
        size = (size + page - 1) / page * page;
        table = VirtualAlloc(NULL, size, MEM_RESERVE | MEM_COMMIT | MEM_LARGE_PAGES, PAGE_READWRITE);
    }
    CloseHandle(token);
    return table;
}

// zeroed memory on a 2 MB boundary, 0 if there isn't any
FROM_ASM void* big_table(size_t size)
{
    const uintptr_t big = 2 << 20;
    size = (size + big - 1) & ~(big - 1);
    void* table = big_pages(size);
    if (table != NULL)
    {
        return table;
    }

    // 2 MB more of addresses than it needs, only the part from the first boundary on gets memory
    char* room = VirtualAlloc(NULL, size + big, MEM_RESERVE, PAGE_NOACCESS);
    if (room == NULL)
    {
        return NULL;
    }
    char* start = (char*)(((uintptr_t)room + big - 1) & ~(big - 1));
    if (VirtualAlloc(start, size, MEM_COMMIT, PAGE_READWRITE) == NULL)
    {
        VirtualFree(room, 0, MEM_RELEASE);
        return NULL;
    }
    return start;
}

FROM_ASM int win_munmap(void* table, size_t size)
{
    MEMORY_BASIC_INFORMATION info;
    (void)size;
    return VirtualQuery(table, &info, sizeof(info)) != 0 && VirtualFree(info.AllocationBase, 0, MEM_RELEASE) ? 0 : -1;
}

FROM_ASM int64_t win_write(int file, const void* text, size_t size)
{
    DWORD done = 0;
    (void)file;
    return WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), text, (DWORD)size, &done, NULL) ? (int64_t)done : -1;
}

// 0 when the gui has gone
FROM_ASM int64_t win_read(int file, void* text, size_t size)
{
    DWORD got = 0;
    (void)file;
    return ReadFile(GetStdHandle(STD_INPUT_HANDLE), text, (DWORD)size, &got, NULL) ? (int64_t)got : 0;
}

FROM_ASM int win_clock_gettime(int which, int64_t* time)
{
    LARGE_INTEGER now, rate;
    (void)which;
    QueryPerformanceFrequency(&rate);
    QueryPerformanceCounter(&now);
    time[0] = now.QuadPart / rate.QuadPart;
    time[1] = now.QuadPart % rate.QuadPart * 1000000000 / rate.QuadPart;
    return 0;
}

FROM_ASM int win_usleep(unsigned micros)
{
    Sleep((micros + 999) / 1000);
    return 0;
}

FROM_ASM int win_strcmp(const char* a, const char* b)
{
    while (*a != 0 && *a == *b)
    {
        a++;
        b++;
    }
    return (unsigned char)*a - (unsigned char)*b;
}

typedef void* (FROM_ASM* thread_start)(void*);

struct thread_job
{
    thread_start run;
    void* data;
};

static DWORD WINAPI run_thread(void* p)
{
    struct thread_job job = *(struct thread_job*)p;
    free(p);
    job.run(job.data);
    return 0;
}

FROM_ASM int win_pthread_create(HANDLE* thread, const void* attributes, thread_start run, void* data)
{
    struct thread_job* job = malloc(sizeof(*job));
    (void)attributes;
    if (job == NULL)
    {
        return 1;
    }
    job->run = run;
    job->data = data;
    *thread = CreateThread(NULL, 0, run_thread, job, 0, NULL);
    if (*thread == NULL)
    {
        free(job);
        return 1;
    }
    return 0;
}

FROM_ASM int win_pthread_join(HANDLE thread, void** result)
{
    (void)result;
    WaitForSingleObject(thread, INFINITE);
    CloseHandle(thread);
    return 0;
}

FROM_ASM int asm_main(int argc, char** argv);

int main(int argc, char** argv)
{
    return asm_main(argc, argv);
}
