// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
//
// Safe in-process self-re-exec for single-process macOS games (e.g. GameMaker
// multi-chapter game_change() calling fork() + execl(self, "-game", ...),
// direct exec*(), posix_spawn(self), or NSWorkspace openApplicationAtURL:self).
//
// Only non-ObjC writable data sections (__data, __common, __bss) are captured
// and restored; ObjC runtime metadata, symbol pointers, __TEXT, and
// __DATA_CONST stay untouched so libobjc never sees duplicate classes.

#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <mach-o/loader.h>
#include <mach/vm_prot.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

enum {
    DECK_REEXEC_MAX_ARGS = 64,
    DECK_REEXEC_MAX_ARG_LEN = 4096,
    DECK_REEXEC_MAX_DEFERRED_CLOSES = 64,
    DECK_REEXEC_MAX_SNAPSHOT_BYTES = 64u * 1024u * 1024u,
    DECK_REEXEC_SLICE_US = 15000,
    DECK_REEXEC_WAIT_SLICE_NS = 20000000,
    DECK_REEXEC_POLL_SLICE_MS = 20,
};

#ifdef DECK_REEXEC_TEST
extern const char *deckReexecTestSelfPath(void);
extern bool deckReexecTestInside(const void *addr, size_t size);
extern void deckReexecTestNotifyStop(void);
extern void deckReexecTestSetPendingFlag(bool pending);
#define DECK_REEXEC_SELF_PATH() deckReexecTestSelfPath()
#define DECK_REEXEC_INSIDE(p, s) deckReexecTestInside((p), (s))
#define DECK_REEXEC_LOG(...) ((void)0)
#else
#define DECK_REEXEC_SELF_PATH() (guest.path)
#define DECK_REEXEC_INSIDE(p, s) inside((p), (s))
#define DECK_REEXEC_LOG(...) LOG(__VA_ARGS__)
#endif

static void deckReexecSetPendingFlag(bool pending) {
#ifdef DECK_REEXEC_TEST
    deckReexecTestSetPendingFlag(pending);
#else
    static void (*setter)(bool);
    if (!setter) setter = (void (*)(bool))dlsym(RTLD_DEFAULT, "AKSetReexecPending");
    if (setter) setter(pending);
#endif
}

static void deckReexecNotifyStop(void) {
#ifdef DECK_REEXEC_TEST
    deckReexecTestNotifyStop();
#else
    static void (*stopper)(void);
    if (!stopper) stopper = (void (*)(void))dlsym(RTLD_DEFAULT, "DeckStopAppKitForReexec");
    if (stopper) stopper();
#endif
}

#ifndef DECK_REEXEC_TEST
static void deckReexecRegisterBundleHandler(bool (*handler)(NSArray *, NSDictionary *)) {
    void (*reg)(bool (*)(NSArray *, NSDictionary *)) =
        (void (*)(bool (*)(NSArray *, NSDictionary *)))dlsym(RTLD_DEFAULT, "AKSetBundleReexecHandler");
    if (reg) reg(handler);
}
#endif

// MARK: - Writable non-ObjC section snapshots

typedef struct {
    uintptr_t address;
    size_t size;
    void *backup; // NULL means zero-fill (__common / __bss)
} DeckDataSection;

static DeckDataSection *deckDataSections;
static size_t deckDataSectionCount;
static size_t deckDataSectionCapacity;
static size_t deckDataSnapshotBytes;
static bool deckReexecSnapshotsReady;

static bool deckReexecAppendSection(uintptr_t address, size_t size, bool copyBytes) {
    if (!size) return true;
    if (copyBytes && size > DECK_REEXEC_MAX_SNAPSHOT_BYTES - deckDataSnapshotBytes) {
        DECK_REEXEC_LOG("[reexec] snapshot cap reached at %zu bytes\n", deckDataSnapshotBytes);
        return false;
    }
    if (deckDataSectionCount == deckDataSectionCapacity) {
        size_t next = deckDataSectionCapacity ? deckDataSectionCapacity * 2 : 32;
        DeckDataSection *grown = realloc(deckDataSections, next * sizeof(*grown));
        if (!grown) return false;
        deckDataSections = grown;
        deckDataSectionCapacity = next;
    }
    void *backup = NULL;
    if (copyBytes) {
        backup = malloc(size);
        if (!backup) return false;
        memcpy(backup, (const void *)address, size);
        deckDataSnapshotBytes += size;
    }
    deckDataSections[deckDataSectionCount++] = (DeckDataSection){
        .address = address,
        .size = size,
        .backup = backup,
    };
    return true;
}

static bool deckReexecCaptureHeader(const struct mach_header_64 *header, uint64_t slide) {
    if (!header || header->magic != MH_MAGIC_64) return false;
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    const uint8_t *end = cursor + header->sizeofcmds;
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if ((size_t)(end - cursor) < sizeof(struct load_command)) return false;
        const struct load_command *lc = (const struct load_command *)cursor;
        if (lc->cmdsize < sizeof(struct load_command) || lc->cmdsize > (size_t)(end - cursor)) return false;
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if ((seg->initprot & VM_PROT_WRITE) &&
                lc->cmdsize >= sizeof(struct segment_command_64) + seg->nsects * sizeof(struct section_64)) {
                const struct section_64 *sects = (const struct section_64 *)(seg + 1);
                for (uint32_t s = 0; s < seg->nsects; s++) {
                    const struct section_64 *sect = &sects[s];
                    uint32_t type = sect->flags & SECTION_TYPE;
                    uintptr_t addr = (uintptr_t)(sect->addr + slide);
                    size_t size = (size_t)sect->size;
                    if (!size) continue;
                    if (type == S_REGULAR && !strncmp(sect->sectname, "__data", 16)) {
                        if (!deckReexecAppendSection(addr, size, true)) return false;
                    } else if (type == S_ZEROFILL &&
                               (!strncmp(sect->sectname, "__common", 16) ||
                                !strncmp(sect->sectname, "__bss", 16))) {
                        if (!deckReexecAppendSection(addr, size, false)) return false;
                    }
                }
            }
        }
        cursor += lc->cmdsize;
    }
    return true;
}

static void deckReexecRestoreSections(void) {
    for (size_t i = 0; i < deckDataSectionCount; i++) {
        DeckDataSection *s = &deckDataSections[i];
        if (s->backup) memcpy((void *)s->address, s->backup, s->size);
        else memset((void *)s->address, 0, s->size);
    }
}

static void deckReexecDiscardSnapshots(void) {
    for (size_t i = 0; i < deckDataSectionCount; i++) free(deckDataSections[i].backup);
    free(deckDataSections);
    deckDataSections = NULL;
    deckDataSectionCount = 0;
    deckDataSectionCapacity = 0;
    deckDataSnapshotBytes = 0;
    deckReexecSnapshotsReady = false;
}

// MARK: - Generation-scoped __cxa_atexit / atexit

typedef struct {
    void (*fn)(void *);
    void *arg;
    void *dso;
    uint32_t gen;
} DeckAtexitEntry;

static pthread_mutex_t deckAtexitLock = PTHREAD_MUTEX_INITIALIZER;
static DeckAtexitEntry *deckAtexitEntries;
static size_t deckAtexitCount;
static size_t deckAtexitCapacity;
static pthread_once_t deckAtexitOnce = PTHREAD_ONCE_INIT;

static atomic_uint_fast32_t deckReexecGen = 1;
static atomic_uint_fast32_t deckReexecRetiredGen = 0;
static atomic_int deckReexecLiveThreads = 0;
static _Thread_local uint32_t deckThreadGen = 0;
static pthread_key_t deckThreadKey;
static pthread_once_t deckThreadKeyOnce = PTHREAD_ONCE_INIT;

static void deckReexecRunAtexitOnHostExit(void) {
    pthread_mutex_lock(&deckAtexitLock);
    DeckAtexitEntry *entries = deckAtexitEntries;
    size_t count = deckAtexitCount;
    deckAtexitEntries = NULL;
    deckAtexitCount = 0;
    deckAtexitCapacity = 0;
    pthread_mutex_unlock(&deckAtexitLock);
    uint32_t retired = atomic_load(&deckReexecRetiredGen);
    for (size_t i = count; i > 0; i--) {
        if (entries[i - 1].gen > retired && entries[i - 1].fn) {
            entries[i - 1].fn(entries[i - 1].arg);
        }
    }
    free(entries);
}

static void deckReexecRegisterHostAtexit(void) {
    atexit(deckReexecRunAtexitOnHostExit);
}

static int deckReexecCxaAtexit(void (*fn)(void *), void *arg, void *dso) {
    if (!fn) return 0;
    pthread_once(&deckAtexitOnce, deckReexecRegisterHostAtexit);
    uint32_t gen = atomic_load(&deckReexecGen);
    pthread_mutex_lock(&deckAtexitLock);
    if (deckAtexitCount == deckAtexitCapacity) {
        size_t next = deckAtexitCapacity ? deckAtexitCapacity * 2 : 64;
        DeckAtexitEntry *grown = realloc(deckAtexitEntries, next * sizeof(*grown));
        if (!grown) {
            pthread_mutex_unlock(&deckAtexitLock);
            return -1;
        }
        deckAtexitEntries = grown;
        deckAtexitCapacity = next;
    }
    deckAtexitEntries[deckAtexitCount++] = (DeckAtexitEntry){
        .fn = fn,
        .arg = arg,
        .dso = dso,
        .gen = gen,
    };
    pthread_mutex_unlock(&deckAtexitLock);
    return 0;
}

static void deckReexecRunPlainAtexit(void *arg) {
    void (*fn)(void) = (void (*)(void))arg;
    if (fn) fn();
}

static int deckReexecAtexit(void (*fn)(void)) {
    return fn ? deckReexecCxaAtexit(deckReexecRunPlainAtexit, (void *)fn, NULL) : 0;
}

static void deckReexecClearAtexit(uint32_t retiredGen) {
    pthread_mutex_lock(&deckAtexitLock);
    size_t write = 0;
    for (size_t i = 0; i < deckAtexitCount; i++) {
        if (deckAtexitEntries[i].gen > retiredGen) {
            deckAtexitEntries[write++] = deckAtexitEntries[i];
        }
    }
    deckAtexitCount = write;
    pthread_mutex_unlock(&deckAtexitLock);
}

// MARK: - Generation-tracked guest threads & quiescent waits

typedef struct {
    void *(*start)(void *);
    void *arg;
    uint32_t gen;
} DeckThreadContext;

static void deckReexecThreadDestructor(void *value) {
    if (value) atomic_fetch_sub(&deckReexecLiveThreads, 1);
}

static void deckReexecInitThreadKey(void) {
    pthread_key_create(&deckThreadKey, deckReexecThreadDestructor);
}

static inline bool deckThreadRetired(void) {
    uint32_t gen = deckThreadGen;
    return gen != 0 && gen <= atomic_load_explicit(&deckReexecRetiredGen, memory_order_acquire);
}

static void *deckReexecThreadStart(void *raw) {
    DeckThreadContext *ctx = (DeckThreadContext *)raw;
    void *(*start)(void *) = ctx->start;
    void *arg = ctx->arg;
    uint32_t gen = ctx->gen;
    free(ctx);
    deckThreadGen = gen;
    pthread_setspecific(deckThreadKey, (void *)(uintptr_t)gen);
    if (deckThreadRetired()) return NULL;
    return start(arg);
}

static int deckReexecPthreadCreate(pthread_t *thread, const pthread_attr_t *attr,
                                   void *(*start)(void *), void *arg) {
    pthread_once(&deckThreadKeyOnce, deckReexecInitThreadKey);
    uint32_t gen = atomic_load_explicit(&deckReexecGen, memory_order_acquire);
    if (gen <= atomic_load_explicit(&deckReexecRetiredGen, memory_order_acquire)) {
        return EAGAIN;
    }
    DeckThreadContext *ctx = malloc(sizeof(*ctx));
    if (!ctx) return ENOMEM;
    ctx->start = start;
    ctx->arg = arg;
    ctx->gen = gen;
    atomic_fetch_add(&deckReexecLiveThreads, 1);
    int rc = pthread_create(thread, attr, deckReexecThreadStart, ctx);
    if (rc != 0) {
        atomic_fetch_sub(&deckReexecLiveThreads, 1);
        free(ctx);
    }
    return rc;
}

static uint64_t deckReexecMonotonicNs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static int deckReexecUsleep(useconds_t usec) {
    if (!deckThreadGen) return usleep(usec);
    uint64_t remaining = usec;
    while (remaining > 0) {
        if (deckThreadRetired()) pthread_exit(NULL);
        useconds_t chunk = remaining > DECK_REEXEC_SLICE_US ? DECK_REEXEC_SLICE_US : (useconds_t)remaining;
        int rc = usleep(chunk);
        if (deckThreadRetired()) pthread_exit(NULL);
        if (rc != 0) return rc;
        remaining -= chunk;
    }
    return 0;
}

static int deckReexecNanosleep(const struct timespec *req, struct timespec *rem) {
    if (!deckThreadGen || !req || req->tv_sec < 0 || req->tv_nsec < 0 || req->tv_nsec >= 1000000000L) {
        return nanosleep(req, rem);
    }
    uint64_t target = deckReexecMonotonicNs() +
        (uint64_t)req->tv_sec * 1000000000ull + (uint64_t)req->tv_nsec;
    for (;;) {
        if (deckThreadRetired()) pthread_exit(NULL);
        uint64_t now = deckReexecMonotonicNs();
        if (now >= target) {
            if (rem) *rem = (struct timespec){0, 0};
            return 0;
        }
        uint64_t left = target - now;
        uint64_t slice = left > DECK_REEXEC_WAIT_SLICE_NS ? DECK_REEXEC_WAIT_SLICE_NS : left;
        struct timespec step = {
            .tv_sec = (time_t)(slice / 1000000000ull),
            .tv_nsec = (long)(slice % 1000000000ull),
        };
        struct timespec stepRem = {0, 0};
        int rc = nanosleep(&step, &stepRem);
        if (deckThreadRetired()) pthread_exit(NULL);
        if (rc != 0) {
            if (rem) {
                uint64_t cur = deckReexecMonotonicNs();
                uint64_t after = target > cur ? target - cur : 0;
                rem->tv_sec = (time_t)(after / 1000000000ull);
                rem->tv_nsec = (long)(after % 1000000000ull);
            }
            return rc;
        }
    }
}

static unsigned int deckReexecSleep(unsigned int seconds) {
    if (!deckThreadGen) return sleep(seconds);
    struct timespec req = {.tv_sec = (time_t)seconds, .tv_nsec = 0};
    struct timespec rem = {0, 0};
    if (deckReexecNanosleep(&req, &rem) != 0) return (unsigned int)rem.tv_sec;
    return 0;
}

static int deckReexecSchedYield(void) {
    if (deckThreadRetired()) pthread_exit(NULL);
    return sched_yield();
}

static int deckReexecCondWait(pthread_cond_t *cond, pthread_mutex_t *mutex) {
    if (!deckThreadGen) return pthread_cond_wait(cond, mutex);
    for (;;) {
        if (deckThreadRetired()) {
            pthread_mutex_unlock(mutex);
            pthread_exit(NULL);
        }
        struct timespec slice = {.tv_sec = 0, .tv_nsec = DECK_REEXEC_WAIT_SLICE_NS};
        int rc = pthread_cond_timedwait_relative_np(cond, mutex, &slice);
        if (deckThreadRetired()) {
            pthread_mutex_unlock(mutex);
            pthread_exit(NULL);
        }
        if (rc != ETIMEDOUT) return rc;
    }
}

static int deckReexecCondTimedWait(pthread_cond_t *cond, pthread_mutex_t *mutex,
                                   const struct timespec *abstime) {
    if (!deckThreadGen || !abstime) return pthread_cond_timedwait(cond, mutex, abstime);
    for (;;) {
        if (deckThreadRetired()) {
            pthread_mutex_unlock(mutex);
            pthread_exit(NULL);
        }
        struct timeval tv;
        gettimeofday(&tv, NULL);
        int64_t nowNs = (int64_t)tv.tv_sec * 1000000000LL + (int64_t)tv.tv_usec * 1000LL;
        int64_t targetNs = (int64_t)abstime->tv_sec * 1000000000LL + (int64_t)abstime->tv_nsec;
        if (targetNs <= nowNs) return ETIMEDOUT;
        int64_t left = targetNs - nowNs;
        int64_t stepNs = left > DECK_REEXEC_WAIT_SLICE_NS ? DECK_REEXEC_WAIT_SLICE_NS : left;
        struct timespec slice = {
            .tv_sec = (time_t)(stepNs / 1000000000LL),
            .tv_nsec = (long)(stepNs % 1000000000LL),
        };
        int rc = pthread_cond_timedwait_relative_np(cond, mutex, &slice);
        if (deckThreadRetired()) {
            pthread_mutex_unlock(mutex);
            pthread_exit(NULL);
        }
        if (rc != ETIMEDOUT) return rc;
    }
}

static int deckReexecCondRelativeWait(pthread_cond_t *cond, pthread_mutex_t *mutex,
                                      const struct timespec *rel) {
    if (!deckThreadGen || !rel) return pthread_cond_timedwait_relative_np(cond, mutex, rel);
    if (rel->tv_sec < 0 || rel->tv_nsec < 0 || rel->tv_nsec >= 1000000000L) {
        return pthread_cond_timedwait_relative_np(cond, mutex, rel);
    }
    uint64_t target = deckReexecMonotonicNs() +
        (uint64_t)rel->tv_sec * 1000000000ull + (uint64_t)rel->tv_nsec;
    for (;;) {
        if (deckThreadRetired()) {
            pthread_mutex_unlock(mutex);
            pthread_exit(NULL);
        }
        uint64_t now = deckReexecMonotonicNs();
        if (now >= target) return ETIMEDOUT;
        uint64_t left = target - now;
        uint64_t stepNs = left > DECK_REEXEC_WAIT_SLICE_NS ? DECK_REEXEC_WAIT_SLICE_NS : left;
        struct timespec slice = {
            .tv_sec = (time_t)(stepNs / 1000000000ull),
            .tv_nsec = (long)(stepNs % 1000000000ull),
        };
        int rc = pthread_cond_timedwait_relative_np(cond, mutex, &slice);
        if (deckThreadRetired()) {
            pthread_mutex_unlock(mutex);
            pthread_exit(NULL);
        }
        if (rc != ETIMEDOUT) return rc;
    }
}

static int deckReexecPoll(struct pollfd *fds, nfds_t nfds, int timeoutMs) {
    if (!deckThreadGen) return poll(fds, nfds, timeoutMs);
    bool finite = timeoutMs >= 0;
    uint64_t deadline = finite ? deckReexecMonotonicNs() + (uint64_t)timeoutMs * 1000000ull : 0;
    for (;;) {
        if (deckThreadRetired()) pthread_exit(NULL);
        int slice = DECK_REEXEC_POLL_SLICE_MS;
        if (finite) {
            uint64_t now = deckReexecMonotonicNs();
            if (now >= deadline) return 0;
            uint64_t leftMs = (deadline - now + 999999ull) / 1000000ull;
            if (leftMs < (uint64_t)slice) slice = (int)leftMs;
        }
        int rc = poll(fds, nfds, slice);
        if (deckThreadRetired()) pthread_exit(NULL);
        if (rc != 0) return rc;
        if (finite && deckReexecMonotonicNs() >= deadline) return 0;
    }
}

static int deckReexecSelect(int nfds, fd_set *rfds, fd_set *wfds, fd_set *efds,
                            struct timeval *timeout) {
    if (!deckThreadGen) return select(nfds, rfds, wfds, efds, timeout);
    bool finite = timeout != NULL;
    uint64_t deadline = 0;
    if (finite) {
        if (timeout->tv_sec < 0 || timeout->tv_usec < 0 || timeout->tv_usec >= 1000000) {
            return select(nfds, rfds, wfds, efds, timeout);
        }
        deadline = deckReexecMonotonicNs() +
            (uint64_t)timeout->tv_sec * 1000000000ull + (uint64_t)timeout->tv_usec * 1000ull;
    }
    fd_set savedR, savedW, savedE;
    if (rfds) savedR = *rfds;
    if (wfds) savedW = *wfds;
    if (efds) savedE = *efds;
    for (;;) {
        if (deckThreadRetired()) pthread_exit(NULL);
        if (rfds) *rfds = savedR;
        if (wfds) *wfds = savedW;
        if (efds) *efds = savedE;
        uint64_t sliceUs = DECK_REEXEC_POLL_SLICE_MS * 1000ull;
        if (finite) {
            uint64_t now = deckReexecMonotonicNs();
            if (now >= deadline) {
                if (rfds) FD_ZERO(rfds);
                if (wfds) FD_ZERO(wfds);
                if (efds) FD_ZERO(efds);
                return 0;
            }
            uint64_t leftUs = (deadline - now + 999ull) / 1000ull;
            if (leftUs < sliceUs) sliceUs = leftUs;
        }
        struct timeval slice = {
            .tv_sec = (time_t)(sliceUs / 1000000ull),
            .tv_usec = (suseconds_t)(sliceUs % 1000000ull),
        };
        int rc = select(nfds, rfds, wfds, efds, &slice);
        if (deckThreadRetired()) pthread_exit(NULL);
        if (rc != 0) return rc;
        if (finite && deckReexecMonotonicNs() >= deadline) return 0;
    }
}

static bool deckReexecDrainThreads(uint32_t retiringGen, unsigned timeoutMs) {
    atomic_store_explicit(&deckReexecRetiredGen, retiringGen, memory_order_release);
    uint64_t deadline = deckReexecMonotonicNs() + (uint64_t)timeoutMs * 1000000ull;
    for (;;) {
        if (atomic_load(&deckReexecLiveThreads) <= 0) return true;
        if (deckReexecMonotonicNs() >= deadline) {
            DECK_REEXEC_LOG("[reexec] drain timeout gen=%u live=%d\n",
                            retiringGen, atomic_load(&deckReexecLiveThreads));
            return false;
        }
        usleep(5000);
    }
}

static uint32_t deckReexecAdvanceGen(void) {
    return atomic_fetch_add_explicit(&deckReexecGen, 1, memory_order_acq_rel) + 1;
}

// MARK: - Guest NSTimer tracking

static NSHashTable<NSTimer *> *deckGuestTimers(void) {
    static NSHashTable<NSTimer *> *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ table = [NSHashTable weakObjectsHashTable]; });
    return table;
}

static void deckReexecTrackTimer(NSTimer *timer, const void *caller, id target) {
    if (!timer) return;
    bool fromGuest = DECK_REEXEC_INSIDE(caller, 1);
    if (!fromGuest && target) {
        fromGuest = DECK_REEXEC_INSIDE((__bridge void *)object_getClass(target), 1);
    }
    if (!fromGuest) return;
    NSHashTable<NSTimer *> *table = deckGuestTimers();
    @synchronized (table) { [table addObject:timer]; }
}

static NSTimer *(*origScheduledTimerTarget)(id, SEL, NSTimeInterval, id, SEL, id, BOOL);
static NSTimer *(*origTimerTarget)(id, SEL, NSTimeInterval, id, SEL, id, BOOL);
static NSTimer *(*origScheduledTimerBlock)(id, SEL, NSTimeInterval, BOOL, void (^)(NSTimer *));
static NSTimer *(*origTimerBlock)(id, SEL, NSTimeInterval, BOOL, void (^)(NSTimer *));

static NSTimer *deckScheduledTimerTarget(id self, SEL _cmd, NSTimeInterval ti, id target,
                                         SEL sel, id userInfo, BOOL repeats) {
    NSTimer *timer = origScheduledTimerTarget(self, _cmd, ti, target, sel, userInfo, repeats);
    deckReexecTrackTimer(timer, __builtin_return_address(0), target);
    return timer;
}

static NSTimer *deckTimerTarget(id self, SEL _cmd, NSTimeInterval ti, id target,
                                SEL sel, id userInfo, BOOL repeats) {
    NSTimer *timer = origTimerTarget(self, _cmd, ti, target, sel, userInfo, repeats);
    deckReexecTrackTimer(timer, __builtin_return_address(0), target);
    return timer;
}

static NSTimer *deckScheduledTimerBlock(id self, SEL _cmd, NSTimeInterval ti, BOOL repeats,
                                        void (^block)(NSTimer *)) {
    NSTimer *timer = origScheduledTimerBlock(self, _cmd, ti, repeats, block);
    deckReexecTrackTimer(timer, __builtin_return_address(0), nil);
    return timer;
}

static NSTimer *deckTimerBlock(id self, SEL _cmd, NSTimeInterval ti, BOOL repeats,
                               void (^block)(NSTimer *)) {
    NSTimer *timer = origTimerBlock(self, _cmd, ti, repeats, block);
    deckReexecTrackTimer(timer, __builtin_return_address(0), nil);
    return timer;
}

static void deckReexecInstallTimerHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class meta = object_getClass(NSTimer.class);
        if (!meta) return;
        Method m1 = class_getClassMethod(NSTimer.class,
            @selector(scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:));
        Method m2 = class_getClassMethod(NSTimer.class,
            @selector(timerWithTimeInterval:target:selector:userInfo:repeats:));
        Method m3 = class_getClassMethod(NSTimer.class,
            @selector(scheduledTimerWithTimeInterval:repeats:block:));
        Method m4 = class_getClassMethod(NSTimer.class,
            @selector(timerWithTimeInterval:repeats:block:));
        if (m1) origScheduledTimerTarget = (void *)method_setImplementation(m1, (IMP)deckScheduledTimerTarget);
        if (m2) origTimerTarget = (void *)method_setImplementation(m2, (IMP)deckTimerTarget);
        if (m3) origScheduledTimerBlock = (void *)method_setImplementation(m3, (IMP)deckScheduledTimerBlock);
        if (m4) origTimerBlock = (void *)method_setImplementation(m4, (IMP)deckTimerBlock);
    });
}

static void deckReexecInvalidateTimers(void) {
    NSHashTable<NSTimer *> *table = deckGuestTimers();
    NSArray<NSTimer *> *snapshot;
    @synchronized (table) {
        snapshot = table.allObjects;
        [table removeAllObjects];
    }
    for (NSTimer *timer in snapshot) {
        [timer invalidate];
    }
}

// MARK: - Environment save/restore & virtual fork/exec state

static bool deckInVirtualFork;
static char **deckSavedEnviron;
static int deckDeferredCloses[DECK_REEXEC_MAX_DEFERRED_CLOSES];
static size_t deckDeferredCloseCount;

#if defined(__aarch64__)
enum {
    DECK_REEXEC_FORK_STACK_BYTES = 16384,
};

typedef struct {
    uint64_t x[10]; // x19..x28
    uint64_t fp;    // x29
    uint64_t lr;    // x30
    uint64_t sp;
    uint64_t pad;
    double d[8];    // d8..d15
    uint64_t pad2;
    uint64_t pad3;
} __attribute__((aligned(16))) DeckForkCtx;

_Static_assert(offsetof(DeckForkCtx, x) == 0, "DeckForkCtx.x offset");
_Static_assert(offsetof(DeckForkCtx, fp) == 80, "DeckForkCtx.fp offset");
_Static_assert(offsetof(DeckForkCtx, lr) == 88, "DeckForkCtx.lr offset");
_Static_assert(offsetof(DeckForkCtx, sp) == 96, "DeckForkCtx.sp offset");
_Static_assert(offsetof(DeckForkCtx, d) == 112, "DeckForkCtx.d offset");
_Static_assert(sizeof(DeckForkCtx) == 192, "DeckForkCtx size");

__attribute__((aligned(16), visibility("hidden"), used))
DeckForkCtx deckForkCtx __asm__("_deck_reexec_fork_ctx");
static uint8_t deckForkStackBuf[DECK_REEXEC_FORK_STACK_BYTES];
static size_t deckForkStackSize;
#endif

static pthread_mutex_t deckPendingLock = PTHREAD_MUTEX_INITIALIZER;
static bool deckReexecPending;
static char **deckPendingArgv;
static int deckPendingArgc;
static char **deckPendingEnvp;

static void deckFreeStringArray(char **list) {
    if (!list) return;
    for (size_t i = 0; list[i]; i++) free(list[i]);
    free(list);
}

static char **deckCopyStringArray(const char *const *source, size_t maxCount, size_t maxLen,
                                  const char *skipKey, int *outCount) {
    size_t count = 0;
    size_t skipLen = skipKey ? strlen(skipKey) : 0;
    if (source) {
        while (count < maxCount && source[count]) count++;
    }
    char **copy = calloc(count + 1, sizeof(*copy));
    if (!copy) return NULL;
    size_t write = 0;
    for (size_t i = 0; i < count; i++) {
        const char *item = source[i];
        if (!item) break;
        if (skipKey && !strncmp(item, skipKey, skipLen) && item[skipLen] == '=') continue;
        size_t len = strnlen(item, maxLen + 1);
        if (len > maxLen) len = maxLen;
        char *dup = malloc(len + 1);
        if (!dup) {
            deckFreeStringArray(copy);
            return NULL;
        }
        memcpy(dup, item, len);
        dup[len] = '\0';
        copy[write++] = dup;
    }
    copy[write] = NULL;
    if (outCount) *outCount = (int)write;
    return copy;
}

static char **deckSaveEnviron(void) {
    size_t count = 0;
    if (environ) {
        while (environ[count]) count++;
    }
    return deckCopyStringArray((const char *const *)environ, count, 65536, NULL, NULL);
}

static bool deckIsPreservedHostEnv(const char *entry) {
    static const char *const prefixes[] = {
        "IDECK_MAC_DISPLAY=",
        "TOLKARA_",
        "GLADIOS_",
        "HOME=",
        "TMPDIR=",
        "PATH=",
        "CFFIXED_USER_HOME=",
    };
    for (size_t i = 0; i < sizeof(prefixes) / sizeof(*prefixes); i++) {
        if (!strncmp(entry, prefixes[i], strlen(prefixes[i]))) return true;
    }
    return false;
}

static void deckClearEnviron(void) {
    if (!environ) return;
    size_t count = 0;
    while (environ[count]) count++;
    char **names = calloc(count + 1, sizeof(*names));
    if (!names) return;
    size_t write = 0;
    for (size_t i = 0; i < count; i++) {
        const char *eq = strchr(environ[i], '=');
        if (!eq) continue;
        size_t len = (size_t)(eq - environ[i]);
        char *name = malloc(len + 1);
        if (!name) continue;
        memcpy(name, environ[i], len);
        name[len] = '\0';
        names[write++] = name;
    }
    for (size_t i = 0; i < write; i++) {
        unsetenv(names[i]);
        free(names[i]);
    }
    free(names);
}

static void deckApplyEnvironList(char **list, bool preserveHost) {
    if (!list) return;
    char **preserved = NULL;
    size_t preservedCount = 0;
    if (preserveHost && environ) {
        size_t count = 0;
        while (environ[count]) count++;
        preserved = calloc(count + 1, sizeof(*preserved));
        if (preserved) {
            for (size_t i = 0; i < count; i++) {
                if (deckIsPreservedHostEnv(environ[i])) {
                    preserved[preservedCount++] = strdup(environ[i]);
                }
            }
        }
    }
    deckClearEnviron();
    if (preserved) {
        for (size_t i = 0; i < preservedCount; i++) {
            char *eq = preserved[i] ? strchr(preserved[i], '=') : NULL;
            if (eq) {
                *eq = '\0';
                setenv(preserved[i], eq + 1, 1);
            }
            free(preserved[i]);
        }
        free(preserved);
    }
    for (size_t i = 0; list[i]; i++) {
        char *eq = strchr(list[i], '=');
        if (!eq) continue;
        *eq = '\0';
        if (strcmp(list[i], "GAMEMAKER_EXEC_NOTIFY_PIPE") != 0) {
            setenv(list[i], eq + 1, 1);
        }
        *eq = '=';
    }
}

static void deckRestoreEnviron(char **saved) {
    if (!saved) return;
    deckApplyEnvironList(saved, false);
    deckFreeStringArray(saved);
}

static bool deckMatchesSelfPath(const char *path, bool searchPath) {
    const char *self = DECK_REEXEC_SELF_PATH();
    if (!path || !path[0] || !self || !self[0]) return false;
    if (!strcmp(path, self)) return true;
    char resolved[PATH_MAX], own[PATH_MAX];
    if (realpath(path, resolved) && realpath(self, own) && !strcmp(resolved, own)) return true;
    if (searchPath && !strchr(path, '/')) {
        const char *envPath = getenv("PATH");
        if (envPath && realpath(self, own)) {
            char copy[PATH_MAX * 2];
            strlcpy(copy, envPath, sizeof(copy));
            char *state = NULL;
            for (char *dir = strtok_r(copy, ":", &state); dir; dir = strtok_r(NULL, ":", &state)) {
                char candidate[PATH_MAX];
                if (snprintf(candidate, sizeof(candidate), "%s/%s", dir, path) < (int)sizeof(candidate) &&
                    realpath(candidate, resolved) && !strcmp(resolved, own)) {
                    return true;
                }
            }
        }
    }
    return false;
}

static bool deckScheduleReexec(const char *const *argv, const char *const *envp) {
    const char *self = DECK_REEXEC_SELF_PATH();
    if (!self || !deckReexecSnapshotsReady) return false;
    int argc = 0;
    char **copiedArgv = deckCopyStringArray(argv, DECK_REEXEC_MAX_ARGS, DECK_REEXEC_MAX_ARG_LEN,
                                            NULL, &argc);
    if (!copiedArgv) return false;
    if (argc == 0) {
        deckFreeStringArray(copiedArgv);
        copiedArgv = calloc(2, sizeof(*copiedArgv));
        if (!copiedArgv) return false;
        copiedArgv[0] = strdup(self);
        if (!copiedArgv[0]) {
            free(copiedArgv);
            return false;
        }
        argc = 1;
    }
    char **copiedEnvp = NULL;
    if (envp) {
        size_t envCount = 0;
        while (envp[envCount]) envCount++;
        copiedEnvp = deckCopyStringArray(envp, envCount, 65536, "GAMEMAKER_EXEC_NOTIFY_PIPE", NULL);
        if (!copiedEnvp) {
            deckFreeStringArray(copiedArgv);
            return false;
        }
    }
    pthread_mutex_lock(&deckPendingLock);
    deckFreeStringArray(deckPendingArgv);
    deckFreeStringArray(deckPendingEnvp);
    deckPendingArgv = copiedArgv;
    deckPendingArgc = argc;
    deckPendingEnvp = copiedEnvp;
    deckReexecPending = true;
    pthread_mutex_unlock(&deckPendingLock);
    unsetenv("GAMEMAKER_EXEC_NOTIFY_PIPE");
    deckReexecSetPendingFlag(true);
    deckReexecNotifyStop();
    return true;
}

static bool deckReexecTakePending(int *outArgc, char ***outArgv, char ***outEnvp) {
    pthread_mutex_lock(&deckPendingLock);
    bool pending = deckReexecPending;
    if (pending) {
        *outArgc = deckPendingArgc;
        *outArgv = deckPendingArgv;
        *outEnvp = deckPendingEnvp;
        deckPendingArgc = 0;
        deckPendingArgv = NULL;
        deckPendingEnvp = NULL;
        deckReexecPending = false;
    }
    pthread_mutex_unlock(&deckPendingLock);
    return pending;
}

static bool deckReexecIsPending(void) {
    pthread_mutex_lock(&deckPendingLock);
    bool pending = deckReexecPending;
    pthread_mutex_unlock(&deckPendingLock);
    return pending;
}

static bool deckReexecScheduleBundle(NSArray *args, NSDictionary *env) {
    const char *self = DECK_REEXEC_SELF_PATH();
    if (!self || !deckReexecSnapshotsReady) return false;
    const char *argv[DECK_REEXEC_MAX_ARGS + 1];
    size_t count = 0;
    argv[count++] = self;
    if ([args isKindOfClass:NSArray.class]) {
        for (id item in args) {
            if (count >= DECK_REEXEC_MAX_ARGS) break;
            if ([item isKindOfClass:NSString.class]) {
                argv[count++] = ((NSString *)item).UTF8String;
            }
        }
    }
    argv[count] = NULL;
    char **envp = NULL;
    if ([env isKindOfClass:NSDictionary.class] && env.count > 0) {
        size_t baseCount = 0;
        if (environ) {
            while (environ[baseCount]) baseCount++;
        }
        NSMutableArray<NSString *> *merged = [NSMutableArray arrayWithCapacity:baseCount + env.count];
        for (size_t i = 0; i < baseCount; i++) {
            NSString *entry = [NSString stringWithUTF8String:environ[i]];
            if (!entry) continue;
            NSRange eq = [entry rangeOfString:@"="];
            if (eq.location == NSNotFound) continue;
            NSString *key = [entry substringToIndex:eq.location];
            if ([key isEqualToString:@"GAMEMAKER_EXEC_NOTIFY_PIPE"] || env[key] != nil) continue;
            [merged addObject:entry];
        }
        for (id key in env) {
            id value = env[key];
            if (![key isKindOfClass:NSString.class] || ![value isKindOfClass:NSString.class]) continue;
            if ([(NSString *)key isEqualToString:@"GAMEMAKER_EXEC_NOTIFY_PIPE"]) continue;
            [merged addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
        }
        envp = calloc(merged.count + 1, sizeof(*envp));
        if (envp) {
            for (NSUInteger i = 0; i < merged.count; i++) {
                envp[i] = strdup(merged[i].UTF8String);
            }
        }
    }
    bool ok = deckScheduleReexec(argv, (const char *const *)envp);
    deckFreeStringArray(envp);
    return ok;
}

// MARK: - Virtual fork / exec / posix_spawn hooks

#if defined(__aarch64__)
__attribute__((visibility("hidden"), used))
int deck_reexec_fork_begin(const DeckForkCtx *ctx) __asm__("_deck_reexec_fork_begin");

int deck_reexec_fork_begin(const DeckForkCtx *ctx) {
    if (!deckReexecSnapshotsReady || !pthread_main_np() || deckInVirtualFork || deckReexecIsPending()) {
        errno = EPERM;
        return 0;
    }
    pthread_t self = pthread_self();
    uintptr_t stackTop = (uintptr_t)pthread_get_stackaddr_np(self);
    size_t stackLen = pthread_get_stacksize_np(self);
    if (!stackTop || !stackLen || stackLen > stackTop || ctx->sp < stackTop - stackLen || ctx->sp >= stackTop) {
        errno = EPERM;
        return 0;
    }
    size_t avail = stackTop - ctx->sp;
    size_t copyLen = avail < DECK_REEXEC_FORK_STACK_BYTES ? avail : DECK_REEXEC_FORK_STACK_BYTES;
    memcpy(deckForkStackBuf, (const void *)ctx->sp, copyLen);
    deckForkStackSize = copyLen;
    deckSavedEnviron = deckSaveEnviron();
    deckDeferredCloseCount = 0;
    deckInVirtualFork = true;
    return 1;
}

__asm__(
    ".text\n"
    ".p2align 2\n"
    ".private_extern _deck_reexec_fork_asm\n"
    "_deck_reexec_fork_asm:\n"
    "  adrp x0, _deck_reexec_fork_ctx@PAGE\n"
    "  add  x0, x0, _deck_reexec_fork_ctx@PAGEOFF\n"
    "  stp  x19, x20, [x0, #0]\n"
    "  stp  x21, x22, [x0, #16]\n"
    "  stp  x23, x24, [x0, #32]\n"
    "  stp  x25, x26, [x0, #48]\n"
    "  stp  x27, x28, [x0, #64]\n"
    "  stp  x29, x30, [x0, #80]\n"
    "  mov  x9, sp\n"
    "  str  x9, [x0, #96]\n"
    "  stp  d8,  d9,  [x0, #112]\n"
    "  stp  d10, d11, [x0, #128]\n"
    "  stp  d12, d13, [x0, #144]\n"
    "  stp  d14, d15, [x0, #160]\n"
    "  bl   _deck_reexec_fork_begin\n"
    "  adrp x1, _deck_reexec_fork_ctx@PAGE\n"
    "  add  x1, x1, _deck_reexec_fork_ctx@PAGEOFF\n"
    "  ldr  x30, [x1, #88]\n"
    "  cbz  w0, Ldeck_fork_fail\n"
    "  mov  w0, #0\n"
    "  ret\n"
    "Ldeck_fork_fail:\n"
    "  mov  w0, #-1\n"
    "  ret\n"
    "\n"
    ".p2align 2\n"
    ".private_extern _deck_reexec_fork_resume_asm\n"
    "_deck_reexec_fork_resume_asm:\n"
    "  ldp  x19, x20, [x0, #0]\n"
    "  ldp  x21, x22, [x0, #16]\n"
    "  ldp  x23, x24, [x0, #32]\n"
    "  ldp  x25, x26, [x0, #48]\n"
    "  ldp  x27, x28, [x0, #64]\n"
    "  ldp  x29, x30, [x0, #80]\n"
    "  ldr  x9, [x0, #96]\n"
    "  mov  sp, x9\n"
    "  ldp  d8,  d9,  [x0, #112]\n"
    "  ldp  d10, d11, [x0, #128]\n"
    "  ldp  d12, d13, [x0, #144]\n"
    "  ldp  d14, d15, [x0, #160]\n"
    "  mov  w0, #-1\n"
    "  ret\n"
);

extern pid_t deckReexecFork(void) __asm__("_deck_reexec_fork_asm")
    __attribute__((visibility("hidden"), returns_twice));
extern void deckReexecForkResume(const DeckForkCtx *ctx) __asm__("_deck_reexec_fork_resume_asm")
    __attribute__((visibility("hidden"), noreturn));
#else
static pid_t deckReexecFork(void) {
    errno = EPERM;
    return -1;
}
#endif

static void deckReexecAbortVirtualFork(void) {
    if (!deckInVirtualFork) return;
    deckInVirtualFork = false;
    deckDeferredCloseCount = 0;
    char **saved = deckSavedEnviron;
    deckSavedEnviron = NULL;
    if (deckReexecIsPending()) {
        unsetenv("GAMEMAKER_EXEC_NOTIFY_PIPE");
        deckFreeStringArray(saved);
    } else {
        deckRestoreEnviron(saved);
    }
#if defined(__aarch64__)
    uintptr_t curSp = 0;
    __asm__ volatile("mov %0, sp" : "=r"(curSp));
    if (deckForkStackSize > 0 && curSp < deckForkCtx.sp) {
        memcpy((void *)deckForkCtx.sp, deckForkStackBuf, deckForkStackSize);
    }
    errno = EPERM;
    deckReexecForkResume(&deckForkCtx);
#else
    errno = EPERM;
#endif
}

static int deckReexecClose(int fd) {
    if (!deckInVirtualFork) return close(fd);
    if (deckDeferredCloseCount < DECK_REEXEC_MAX_DEFERRED_CLOSES) {
        deckDeferredCloses[deckDeferredCloseCount++] = fd;
    }
    return 0;
}

static int deckReexecDup(int fd) {
    if (deckInVirtualFork) deckReexecAbortVirtualFork();
    return dup(fd);
}

static int deckReexecDup2(int oldfd, int newfd) {
    if (deckInVirtualFork) deckReexecAbortVirtualFork();
    return dup2(oldfd, newfd);
}

static int deckReexecExecCommon(const char *path, char *const argv[], char *const envp[], bool searchPath) {
    if (deckReexecSnapshotsReady && deckMatchesSelfPath(path, searchPath) &&
        deckScheduleReexec((const char *const *)argv, (const char *const *)envp)) {
        if (deckInVirtualFork) deckReexecAbortVirtualFork();
        errno = EAGAIN;
        return -1;
    }
    if (deckInVirtualFork) deckReexecAbortVirtualFork();
    errno = ENOSYS;
    return -1;
}

static int deckReexecExecv(const char *path, char *const argv[]) {
    return deckReexecExecCommon(path, argv, NULL, false);
}

static int deckReexecExecve(const char *path, char *const argv[], char *const envp[]) {
    return deckReexecExecCommon(path, argv, envp, false);
}

static int deckReexecExecvp(const char *path, char *const argv[]) {
    return deckReexecExecCommon(path, argv, NULL, true);
}

static void deckCollectVarargs(const char *arg0, va_list ap, char *outArgv[DECK_REEXEC_MAX_ARGS + 1],
                               char *const **outEnvp, bool hasEnvp) {
    size_t i = 0;
    if (arg0) {
        outArgv[i++] = (char *)arg0;
        while (i < DECK_REEXEC_MAX_ARGS) {
            char *arg = va_arg(ap, char *);
            if (!arg) break;
            outArgv[i++] = arg;
        }
    }
    outArgv[i] = NULL;
    if (hasEnvp && outEnvp) {
        // Consume any excess arguments beyond cap before reading envp.
        if (i == DECK_REEXEC_MAX_ARGS) {
            while (va_arg(ap, char *) != NULL) {}
        }
        *outEnvp = va_arg(ap, char *const *);
    }
}

static int deckReexecExecl(const char *path, const char *arg0, ...) {
    char *argv[DECK_REEXEC_MAX_ARGS + 1];
    va_list ap;
    va_start(ap, arg0);
    deckCollectVarargs(arg0, ap, argv, NULL, false);
    va_end(ap);
    return deckReexecExecCommon(path, argv, NULL, false);
}

static int deckReexecExecle(const char *path, const char *arg0, ...) {
    char *argv[DECK_REEXEC_MAX_ARGS + 1];
    char *const *envp = NULL;
    va_list ap;
    va_start(ap, arg0);
    deckCollectVarargs(arg0, ap, argv, &envp, true);
    va_end(ap);
    return deckReexecExecCommon(path, argv, envp, false);
}

static int deckReexecExeclp(const char *path, const char *arg0, ...) {
    char *argv[DECK_REEXEC_MAX_ARGS + 1];
    va_list ap;
    va_start(ap, arg0);
    deckCollectVarargs(arg0, ap, argv, NULL, false);
    va_end(ap);
    return deckReexecExecCommon(path, argv, NULL, true);
}

static int deckReexecPosixSpawnCommon(pid_t *pid, const char *path,
                                      const posix_spawn_file_actions_t *actions,
                                      const posix_spawnattr_t *attrs,
                                      char *const argv[], char *const envp[],
                                      bool searchPath) {
    (void)actions;
    (void)attrs;
    if (deckReexecSnapshotsReady && deckMatchesSelfPath(path, searchPath) &&
        deckScheduleReexec((const char *const *)argv, (const char *const *)envp)) {
        if (pid) *pid = getpid();
        return 0;
    }
    return ENOSYS;
}

static int deckReexecPosixSpawn(pid_t *pid, const char *path,
                                const posix_spawn_file_actions_t *actions,
                                const posix_spawnattr_t *attrs,
                                char *const argv[], char *const envp[]) {
    return deckReexecPosixSpawnCommon(pid, path, actions, attrs, argv, envp, false);
}

static int deckReexecPosixSpawnp(pid_t *pid, const char *path,
                                 const posix_spawn_file_actions_t *actions,
                                 const posix_spawnattr_t *attrs,
                                 char *const argv[], char *const envp[]) {
    return deckReexecPosixSpawnCommon(pid, path, actions, attrs, argv, envp, true);
}

static void *DeckReexecHook(const char *name) {
    if (!name) return NULL;
#define REEXEC_HOOK(n, f) if (!strcmp(name, n)) return (void *)&f
    REEXEC_HOOK("fork", deckReexecFork);
    REEXEC_HOOK("vfork", deckReexecFork);
    REEXEC_HOOK("execl", deckReexecExecl);
    REEXEC_HOOK("execle", deckReexecExecle);
    REEXEC_HOOK("execlp", deckReexecExeclp);
    REEXEC_HOOK("execv", deckReexecExecv);
    REEXEC_HOOK("execve", deckReexecExecve);
    REEXEC_HOOK("execvp", deckReexecExecvp);
    REEXEC_HOOK("posix_spawn", deckReexecPosixSpawn);
    REEXEC_HOOK("posix_spawnp", deckReexecPosixSpawnp);
    REEXEC_HOOK("close", deckReexecClose);
    REEXEC_HOOK("dup", deckReexecDup);
    REEXEC_HOOK("dup2", deckReexecDup2);
    REEXEC_HOOK("pthread_create", deckReexecPthreadCreate);
    REEXEC_HOOK("usleep", deckReexecUsleep);
    REEXEC_HOOK("nanosleep", deckReexecNanosleep);
    REEXEC_HOOK("sleep", deckReexecSleep);
    REEXEC_HOOK("sched_yield", deckReexecSchedYield);
    REEXEC_HOOK("pthread_cond_wait", deckReexecCondWait);
    REEXEC_HOOK("pthread_cond_timedwait", deckReexecCondTimedWait);
    REEXEC_HOOK("pthread_cond_timedwait_relative_np", deckReexecCondRelativeWait);
    REEXEC_HOOK("select", deckReexecSelect);
    REEXEC_HOOK("poll", deckReexecPoll);
    REEXEC_HOOK("__cxa_atexit", deckReexecCxaAtexit);
    REEXEC_HOOK("atexit", deckReexecAtexit);
#undef REEXEC_HOOK
    return NULL;
}

#ifndef DECK_REEXEC_TEST
static bool deckReexecPrepare(const GuestImage *mainImage, uint64_t mainSlide,
                              const GuestLinkSet *libraries) {
    deckReexecDiscardSnapshots();
    if (!deckReexecCaptureHeader((const struct mach_header_64 *)guest.arena.executable, mainSlide)) {
        deckReexecDiscardSnapshots();
        return false;
    }
    (void)mainImage;
    for (size_t i = 0; libraries && i < libraries->count; i++) {
        const GuestLibrary *lib = &libraries->libraries[i];
        const struct mach_header_64 *hdr =
            (const struct mach_header_64 *)(lib->image.header_address + lib->slide);
        if (!deckReexecCaptureHeader(hdr, lib->slide)) {
            deckReexecDiscardSnapshots();
            return false;
        }
    }
    deckReexecSnapshotsReady = true;
    deckReexecInstallTimerHooks();
    deckReexecRegisterBundleHandler(deckReexecScheduleBundle);
    LOG("[reexec] snapshots ready sections=%zu bytes=%zu\n",
        deckDataSectionCount, deckDataSnapshotBytes);
    return true;
}
#endif
