/* SPDX-License-Identifier: GPL-3.0-only
 * Opt-in developer capture, never included by the production build. No paths,
 * shader names, inputs, account data or guest memory in the records. The game
 * is already presenting before we create a fresh file. One writer, two small
 * pages. Submission threads never wait for an I/O operation under this lock.
 */
enum deck_event {
    DECK_CLOCK = 1, DECK_PRESENT, DECK_GUEST, DECK_REPLAY, DECK_PREBUILD,
    DECK_GRAPHICS, DECK_COMPUTE, DECK_STRIDE, DECK_RESTORE, DECK_CONVERT,
    DECK_LIBRARY, DECK_FLUSH, DECK_LATENCY, DECK_DRAWABLE, DECK_COMMIT,
    DECK_GPU_RETIRED, DECK_WRITE, DECK_LOST, DECK_LOCK, DECK_CAP,
    DECK_PSO_LOCK, DECK_EAGER_GRAPHICS, DECK_EAGER_COMPUTE,
    DECK_STARVED, DECK_QUEUED, DECK_FENCE, DECK_EXECUTE, DECK_LEAD,
    DECK_READ, DECK_RELOAD, DECK_METAL_RENDER, DECK_METAL_COMPUTE, DECK_CACHE,
    DECK_RESET_WAIT, DECK_RESET_YIELD, DECK_RESET_SLEEP, DECK_RESET_PARK,
    DECK_PIPELINE_CALLS
};
/* Count API calls and deferrals, never library names, blobs or shader data.
 * Calls can precede the first Present. Sample the cumulative counters once per
 * Present and store their deltas, including a separate first-boundary sample. */
enum deck_pipeline_metric {
    DK_CREATE_LIBRARY, DK_STORE, DK_LOAD_GRAPHICS, DK_LOAD_COMPUTE,
    DK_LOAD_STREAM, DK_SERIALIZE, DK_CACHED_BLOB, DK_DEFER_GRAPHICS,
    DK_DEFER_COMPUTE, DK_RELEASE_LIBRARIES, DK_METRICS
};
static volatile UINT deck_calls[DK_METRICS];
static void deck_count(enum deck_pipeline_metric metric) {
    __atomic_fetch_add(&deck_calls[metric], 1u, __ATOMIC_RELAXED);
}
struct deck_record {
    LONG64 start, end;
    UINT kind, thread, count, extra;
};
_Static_assert(sizeof(struct deck_record) == 32, "Frame record ABI");
/* A burst of PSOs can produce several thousand events between Presents.
 * Keep the 16 MiB file cap and the usual small flushes. */
enum { DECK_PAGE = 8192, DECK_LIMIT = 524288, DECK_RESERVE = 4 + DK_METRICS };
static volatile LONG64 deck_gpu_ns;
#ifndef DECK_PARK_ENABLED_DEFINED
#define DECK_PARK_ENABLED_DEFINED
static volatile LONG deck_park_enabled;
#endif
static volatile LONG g_sc_hit, g_sc_miss;
static struct {
    SRWLOCK lock;
    HANDLE file;
    volatile LONG state, writer;
    LONG64 hz;
    UINT used, lost, page, total;
    UINT hits, misses, samples, calls[DK_METRICS];
    struct deck_record rows[2][DECK_PAGE];
} deck_capture;

static void deck_event(UINT kind, LONG64 start, LONG64 end, UINT count, UINT extra) {
    if (__atomic_load_n(&deck_capture.state, __ATOMIC_ACQUIRE) != 1 || end < start) return;
    if ((kind == DECK_REPLAY || kind == DECK_LOCK || kind == DECK_LIBRARY || kind == DECK_CONVERT ||
         kind == DECK_WRITE || kind == DECK_PSO_LOCK || kind == DECK_STARVED || kind == DECK_QUEUED ||
         kind == DECK_FENCE || kind == DECK_EXECUTE || kind == DECK_RESET_WAIT ||
         kind == DECK_RESET_YIELD || kind == DECK_RESET_SLEEP ||
         (kind == DECK_RESET_PARK && !count)) && end - start < deck_capture.hz / 4000) return;
    struct deck_record row = {start, end, kind, GetCurrentThreadId(), count, extra};
    AcquireSRWLockExclusive(&deck_capture.lock);
    /* Never drop a Present boundary or a counter delta on overload. */
    if (deck_capture.used < DECK_PAGE - DECK_RESERVE)
        deck_capture.rows[deck_capture.page][deck_capture.used++] = row;
    else ++deck_capture.lost;
    ReleaseSRWLockExclusive(&deck_capture.lock);
}
static void deck_span(UINT kind, LONG64 start, UINT count) {
    deck_event(kind, start, mad_qpc(), count, 0);
}
/* Observe the original call without holding a probe lock while the caller yields. */
static void deck_reset_pause(DWORD delay) {
    if (__atomic_load_n(&deck_capture.state, __ATOMIC_ACQUIRE) != 1) {
        Sleep(delay);
        return;
    }
    LONG64 start = mad_qpc();
    Sleep(delay);
    deck_span(delay ? DECK_RESET_SLEEP : DECK_RESET_YIELD, start, 1);
}
/* A LEAD record's extra field is the pre-bind window in microseconds
 * plus one. Zero denotes a missing creation timestamp or an older probe. */
static void deck_lead(LONG64 ready, LONG64 bound, UINT compute) {
    if (!bound || __atomic_load_n(&deck_capture.state, __ATOMIC_ACQUIRE) != 1) return;
    UINT age = 0;
    if (ready > 0 && ready <= bound) {
        double us = (double)(bound - ready) * 1000000.0 / deck_capture.hz;
        age = us < 4294967294.0 ? 1u + (UINT)us : 0xffffffffu;
    }
    deck_event(DECK_LEAD, bound, mad_qpc(), compute, age);
}
static void deck_frame(LONG64 start, UINT number) {
    if (InterlockedCompareExchange(&deck_capture.writer, 1, 0)) {
        deck_span(DECK_PRESENT, start, number);
        return;
    }
    if (!deck_capture.state) {
        char path[96];
        LARGE_INTEGER f;
        QueryPerformanceFrequency(&f);
        snprintf(path, sizeof path, "C:\\ideck-frames-%llu.bin", (unsigned long long)start);
        deck_capture.file = CreateFileA(path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_NEW,
                                        FILE_ATTRIBUTE_NORMAL, NULL);
        if (deck_capture.file == INVALID_HANDLE_VALUE || f.QuadPart <= 0) {
            if (deck_capture.file != INVALID_HANDLE_VALUE) CloseHandle(deck_capture.file);
            __atomic_store_n(&deck_capture.state, -1, __ATOMIC_RELEASE);
        } else {
            deck_capture.hz = f.QuadPart;
            UINT version = __atomic_load_n(&deck_park_enabled, __ATOMIC_ACQUIRE) ? 5 : 4;
            deck_capture.rows[0][0] = (struct deck_record){f.QuadPart, start, DECK_CLOCK, 0, version, 32};
            deck_capture.used = 1;
            __atomic_store_n(&deck_capture.state, 1, __ATOMIC_RELEASE);
        }
    }
    if (deck_capture.state == 1) {
        LONG64 now = mad_qpc();
        /* Completed buffers observed since the previous sample, not GPU time of this frame. */
        LONG64 retired = InterlockedExchange64(&deck_gpu_ns, 0);
        UINT thread = GetCurrentThreadId();
        UINT hits = (UINT)__atomic_load_n(&g_sc_hit, __ATOMIC_RELAXED);
        UINT misses = (UINT)__atomic_load_n(&g_sc_miss, __ATOMIC_RELAXED);
        UINT calls[DK_METRICS];
        for (UINT i = 0; i < DK_METRICS; ++i)
            calls[i] = __atomic_load_n(&deck_calls[i], __ATOMIC_RELAXED);
        struct deck_record *flush = NULL;
        UINT n = 0;
        AcquireSRWLockExclusive(&deck_capture.lock);
        struct deck_record *rows = deck_capture.rows[deck_capture.page];
        rows[deck_capture.used++] = (struct deck_record){start, now, DECK_PRESENT, thread, number, 0};
        /* Existing conversion-cache counters only. Exclude work before the
         * first Present. Emit an initial zero too to identify a quiet cache. */
        if (deck_capture.samples && (deck_capture.samples == 1 ||
            hits != deck_capture.hits || misses != deck_capture.misses))
            rows[deck_capture.used++] = (struct deck_record){now, now, DECK_CACHE, thread,
                hits - deck_capture.hits, misses - deck_capture.misses};
        deck_capture.hits = hits;
        deck_capture.misses = misses;
        deck_capture.samples++;
        for (UINT i = 0; i < DK_METRICS; ++i) {
            UINT delta = calls[i] - deck_capture.calls[i];
            if (delta) {
                rows[deck_capture.used++] = (struct deck_record){now, now, DECK_PIPELINE_CALLS, 0, delta, i};
                deck_capture.calls[i] = calls[i];
            }
        }
        if (retired > 0)
            rows[deck_capture.used++] = (struct deck_record){now, now, DECK_GPU_RETIRED, thread, (UINT)(retired / 1000), 0};
        if (deck_capture.used >= 128 || (number & 31u) == 0) {
            flush = deck_capture.rows[deck_capture.page];
            if (deck_capture.lost)
                flush[deck_capture.used++] = (struct deck_record){now, now, DECK_LOST, 0, deck_capture.lost, 0};
            n = deck_capture.used;
            deck_capture.used = deck_capture.lost = 0;
            deck_capture.page ^= 1u;
        }
        ReleaseSRWLockExclusive(&deck_capture.lock);
        if (n) {
            DWORD size = (DWORD)(n * sizeof *flush), done = 0;
            deck_capture.total += n;
            if (deck_capture.total > DECK_LIMIT ||
                !WriteFile(deck_capture.file, flush, size, &done, NULL) || done != size) {
                __atomic_store_n(&deck_capture.state, -1, __ATOMIC_RELEASE);
                CloseHandle(deck_capture.file);
            } else {
                deck_span(DECK_WRITE, now, n);
            }
        }
    }
    InterlockedExchange(&deck_capture.writer, 0);
}
