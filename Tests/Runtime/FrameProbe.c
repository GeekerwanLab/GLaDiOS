// SPDX-License-Identifier: GPL-3.0-only
// Host regression for the actual capture code with simulated QPC and file APIs.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <stdlib.h>

typedef int32_t LONG;
typedef int64_t LONG64;
typedef uint32_t UINT, DWORD;
typedef struct { LONG64 QuadPart; } LARGE_INTEGER;
typedef FILE *HANDLE;
typedef int SRWLOCK;
#define INVALID_HANDLE_VALUE NULL
#define GENERIC_WRITE 1
#define FILE_SHARE_READ 2
#define CREATE_NEW 3
#define FILE_ATTRIBUTE_NORMAL 4
#define InterlockedExchange64(p,n) __atomic_exchange_n((p),(n),__ATOMIC_SEQ_CST)
#define InterlockedExchange(p,n) __atomic_exchange_n((p),(n),__ATOMIC_SEQ_CST)
#define InterlockedCompareExchange(p,n,x) __sync_val_compare_and_swap((p),(x),(n))
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static void AcquireSRWLockExclusive(SRWLOCK *l) { assert(!pthread_mutex_lock(&mutex)); }
static void ReleaseSRWLockExclusive(SRWLOCK *l) { assert(!pthread_mutex_unlock(&mutex)); }
static void QueryPerformanceFrequency(LARGE_INTEGER *v) { v->QuadPart = 1000000; }
static UINT GetCurrentThreadId(void) { return 412; }
static LONG64 stamp = 1000;
static LONG64 mad_qpc(void) { return stamp; }
static DWORD sleep_us, delays[2];
static void Sleep(DWORD delay) {
    assert(delay <= 1);
    assert(!pthread_mutex_trylock(&mutex));
    assert(!pthread_mutex_unlock(&mutex));
    ++delays[delay];
    stamp += sleep_us;
}
static int close_count, short_write, writes;
static HANDLE CreateFileA(const char *s, int a, int b, void *p, int create, int attr, void *q) {
    assert(a == GENERIC_WRITE && b == FILE_SHARE_READ && create == CREATE_NEW);
    assert(!strcmp(s, "C:\\ideck-frames-950.bin"));
    return tmpfile();
}
static void CloseHandle(HANDLE f) { assert(!fclose(f)); ++close_count; }
static int WriteFile(HANDLE f, const void *data, DWORD len, DWORD *done, void *p) {
    // An actual writer must not enter the file system while holding the capture lock.
    assert(!pthread_mutex_trylock(&mutex));
    assert(!pthread_mutex_unlock(&mutex));
    *done = (DWORD)fwrite(data, 1, len - !!short_write, f);
    ++writes;
    stamp += 500;
    return 1;
}
#include "../../Tools/Build/FrameProbe.h"

static void *flood(void *unused) {
    for (int i = 0; i < 5000; ++i) {
        deck_count(DK_LOAD_STREAM);
        deck_event(DECK_GRAPHICS, 1200, 1450, 1, 0);
    }
    return NULL;
}

int main(void) {
    deck_event(DECK_GRAPHICS, 100, 200, 1, 0);
    g_sc_hit = 500;
    g_sc_miss = 99;
    deck_frame(950, 1);
    assert(deck_capture.file && deck_capture.used == 2);
    deck_event(DECK_LOCK, 1100, 1349, 0, 0);
    deck_event(DECK_RESTORE, 1600, 1599, 0, 0);
    assert(deck_capture.used == 2);
    deck_lead(0, 0, 0);
    deck_lead(400, 800, 0);
    assert(deck_capture.rows[0][2].kind == DECK_LEAD && deck_capture.rows[0][2].extra == 401);
    deck_lead(600, 600, 1);
    assert(deck_capture.rows[0][3].extra == 1);
    sleep_us = 249;
    deck_reset_pause(0);
    assert(deck_capture.used == 4);
    sleep_us = 10000;
    deck_reset_pause(0);
    sleep_us = 1000;
    deck_reset_pause(1);
    assert(delays[0] == 2 && delays[1] == 1 && deck_capture.used == 6);
    assert(deck_capture.rows[0][4].kind == DECK_RESET_YIELD);
    assert(deck_capture.rows[0][4].end - deck_capture.rows[0][4].start == 10000);
    assert(deck_capture.rows[0][5].kind == DECK_RESET_SLEEP);
    assert(deck_capture.rows[0][5].end - deck_capture.rows[0][5].start == 1000);
    pthread_t workers[4];
    for (int i = 0; i < 4; ++i) assert(!pthread_create(workers + i, NULL, flood, NULL));
    for (int i = 0; i < 4; ++i) assert(!pthread_join(workers[i], NULL));
    for (UINT i = 0; i < DK_METRICS; ++i) deck_count((enum deck_pipeline_metric)i);
    deck_gpu_ns = 12345000;
    g_sc_hit += 7;
    g_sc_miss += 2;
    stamp = 34000;
    deck_frame(33100, 2);
    assert(deck_capture.page == 1 && deck_capture.used == 1 && writes == 1);
    assert(deck_capture.rows[1][0].kind == DECK_WRITE && deck_capture.rows[1][0].end == 34500);
    struct deck_record rows[DECK_PAGE];
    rewind(deck_capture.file);
    assert(fread(rows, sizeof rows[0], DECK_PAGE, deck_capture.file) == DECK_PAGE);
    assert(rows[0].kind == DECK_CLOCK && rows[0].start == 1000000 && rows[0].count == 4 && rows[0].extra == 32);
    assert(rows[1].kind == DECK_PRESENT && rows[1].count == 1);
    const UINT boundary = DECK_PAGE - DECK_RESERVE;
    assert(rows[boundary].kind == DECK_PRESENT && rows[boundary].count == 2);
    assert(rows[boundary+1].kind == DECK_CACHE && rows[boundary+1].count == 7 && rows[boundary+1].extra == 2);
    for (UINT i = 0; i < DK_METRICS; ++i) {
        const struct deck_record *r = &rows[boundary + 2 + i];
        assert(r->kind == DECK_PIPELINE_CALLS && r->extra == i && r->thread == 0);
        assert(r->count == (i == DK_LOAD_STREAM ? 20001 : 1));
        assert(r->start == r->end && r->end == rows[boundary].end);
    }
    assert(rows[DECK_PAGE - 2].kind == DECK_GPU_RETIRED && rows[DECK_PAGE - 2].count == 12345);
    assert(rows[DECK_PAGE - 1].kind == DECK_LOST && rows[DECK_PAGE - 1].count == 20000 - (boundary - 6));
    assert(fseek(deck_capture.file, 0, SEEK_END) == 0);
    short_write = 1;
    stamp = 67000;
    deck_frame(66000, 32);
    assert(close_count == 1 && deck_capture.state == -1);
    deck_reset_pause(1);
    assert(delays[1] == 2);
    deck_frame(99000, 64);
    assert(close_count == 1 && writes == 2);

    memset(&deck_capture, 0, sizeof deck_capture);
    for (UINT i = 0; i < DK_METRICS; ++i) deck_calls[i] = 0;
    deck_park_enabled = 1;
    short_write = 0;
    stamp = 1000;
    deck_frame(950, 1);
    assert(deck_capture.used == 2 && deck_capture.rows[0][0].count == 5);
    deck_event(DECK_RESET_PARK, 1100, 1349, 0, 0);
    assert(deck_capture.used == 2);
    deck_event(DECK_RESET_PARK, 1100, 1300, 2, 0);
    assert(deck_capture.used == 3 && deck_capture.rows[0][2].count == 2);
    assert(deck_capture.rows[0][2].kind == DECK_RESET_PARK);
    CloseHandle(deck_capture.file);
    puts("PASS bounded frame capture, concurrent overload and short write");
}
