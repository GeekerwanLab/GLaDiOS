// SPDX-License-Identifier: GPL-3.0-only
// The guest addresses below are identifiers. Only the mock page table is read.
#include <assert.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef size_t SIZE_T;
typedef unsigned int ULONG;
typedef uintptr_t UINT_PTR;
typedef uint16_t WCHAR;
typedef uint8_t BYTE;
typedef struct { struct { WCHAR *Buffer; size_t Length; } ImagePathName; } RTL_USER_PROCESS_PARAMETERS;
typedef struct { RTL_USER_PROCESS_PARAMETERS *ProcessParameters; } PEB;
static WCHAR image[] = u"C:\\Steam\\PBZ\\platform\\steam\\pBz.exe";
static RTL_USER_PROCESS_PARAMETERS params = {{image, sizeof(image) - sizeof(WCHAR)}};
static PEB game = {&params}, other = {&params}, *current = &game;
static PEB *ios_jit_current_peb(void) { return current; }

enum { KiB = 1024, MiB = 1024 * KiB, small = 256 * KiB, page = 4096 };
struct file_view {
    char *base;
    size_t size;
    unsigned protect, ios_flags;
    PEB *ios_owner;
};
static struct file_view views[80];
static BYTE pages[small / page];
static unsigned nviews, releases;
static uint64_t now;
static int virtual_mutex;

static void server_enter_uninterrupted_section(int *lock, sigset_t *mask) { assert(!*lock); *lock = 1; }
static void server_leave_uninterrupted_section(int *lock, sigset_t *mask) { assert(*lock); *lock = 0; }
static struct file_view *find_view_range(const void *addr, size_t size)
{
    uintptr_t a = (uintptr_t)addr;
    for (unsigned i = 0; i < nviews; ++i) {
        uintptr_t b = (uintptr_t)views[i].base;
        if (views[i].size && b < a + size && a < b + views[i].size) return &views[i];
    }
    return NULL;
}
static struct file_view *find_view(const void *addr, size_t size) { return find_view_range(addr, size ? size : 1); }
static BYTE get_page_vprot(const void *addr)
{
    struct file_view *v = find_view(addr, 0);
    assert(v && v->size == small);
    return pages[((uintptr_t)addr - (uintptr_t)v->base) / page];
}
static int test_clock(clockid_t id, struct timespec *ts)
{
    assert(id == CLOCK_MONOTONIC);
    ts->tv_sec = now / 1000;
    ts->tv_nsec = now % 1000 * 1000000;
    return 0;
}
static void NtFreeVirtualMemory(int process, void **addr, SIZE_T *size, ULONG type);
#define NtCurrentProcess() 1
#define clock_gettime test_clock
#define dprintf(...) ((void)0)
#include "private_release.h"

static void NtFreeVirtualMemory(int process, void **addr, SIZE_T *size, ULONG type)
{
    struct file_view *v = find_view(*addr, 0);
    assert(process == NtCurrentProcess() && type == MEM_RELEASE && !*size);
    assert(ios_fd_bypass && !virtual_mutex && v && v->base == *addr);
    for (unsigned i = 0; i < ios_fd_n; ++i) assert(ios_fd_ring[i].base != *addr);
    assert(!ios_fd_take(*addr, size));
    v->size = 0;
    ++releases;
}

enum { STATUS_SUCCESS, STATUS_MEMORY_NOT_ALLOCATED, normal_release };
static int release_gate(void **addr_ptr, SIZE_T *size_ptr, ULONG type)
{
    void *addr = *addr_ptr, *base = ROUND_ADDR(addr, page_mask);
    SIZE_T size = *size_ptr;
    #include "release_gate.h"
    return normal_release;
}

static struct file_view *view(size_t size)
{
    assert(nviews < sizeof(views) / sizeof(*views));
    char *base = (char *)(0x7000000000ULL + nviews * 16 * MiB);
    views[nviews] = (struct file_view){ .base = base, .size = size, .ios_owner = &game };
    return &views[nviews++];
}
static void take(struct file_view *v)
{
    SIZE_T held = 0;
    assert(ios_fd_take(v->base, &held) == 1 && held == v->size);
}
static void reject(struct file_view *v)
{
    SIZE_T held = 0;
    assert(!ios_fd_take(v->base, &held) && !held && !ios_fd_n);
}
static void reset(void)
{
    now += 181000;
    ios_fd_drain(0);
    assert(!ios_fd_n && !ios_fd_bytes && !ios_fd_bypass && !virtual_mutex);
    releases = nviews = 0;
    memset(pages, VPROT_COMMITTED | VPROT_READ | VPROT_WRITE, sizeof(pages));
}

static void eligibility(void)
{
    struct file_view *v = view(small);
    unsetenv("MADEIRA_STEAM_HOST_APPID");
    reject(v);
    setenv("MADEIRA_STEAM_HOST_APPID", "41154501", 1);
    reject(v);
    setenv("MADEIRA_STEAM_HOST_APPID", "4115450", 1);
    current = &other; reject(v);
    current = NULL; reject(v);
    current = &game;
    game.ProcessParameters = NULL; reject(v);
    game.ProcessParameters = &params;
    params.ImagePathName.Length -= sizeof(WCHAR); reject(v);
    params.ImagePathName.Length += sizeof(WCHAR);
    image[sizeof(image) / sizeof(WCHAR) - 8] = 'x'; reject(v);
    image[sizeof(image) / sizeof(WCHAR) - 8] = 'p';
    v->ios_flags = IOS_VIEW_QUARANTINED; reject(v);
    v->ios_flags = 0;
    const unsigned excluded[] = {SEC_FILE, SEC_IMAGE, SEC_COMMIT, SEC_RESERVE, VPROT_SYSTEM,
                                 VPROT_PLACEHOLDER, VPROT_READ, VPROT_WRITE, VPROT_COMMITTED};
    for (size_t i = 0; i < sizeof(excluded) / sizeof(*excluded); ++i) {
        v->protect = excluded[i]; reject(v);
    }
    v->protect = 0;
    memset(pages, 0, sizeof(pages)); reject(v);
    pages[0] = VPROT_WRITE; reject(v);
    pages[0] = VPROT_COMMITTED | VPROT_READ; reject(v);
    pages[0] |= VPROT_WRITE;
    const BYTE forbidden[] = {VPROT_EXEC, VPROT_GUARD, VPROT_WRITECOPY};
    for (unsigned i = 0; i < sizeof(forbidden); ++i) {
        pages[sizeof(pages)-1] = VPROT_COMMITTED | forbidden[i]; reject(v);
    }
    pages[sizeof(pages)-1] = 0;
    assert(ideck_small_release_delay(v) == 180000); // Partial commit, only the first page is writable.
    take(v);
    assert(pages[0] == (VPROT_COMMITTED | VPROT_READ | VPROT_WRITE));
    for (unsigned i = 1; i < sizeof(pages); ++i) assert(!pages[i]);
    reset();
    v = view(small);
    v->size = small - page; reject(v);
    v->size = small + page; reject(v);
    v->size = MiB - page; reject(v);
    v->size = 16 * MiB + page; reject(v);
    v->size = small;
    v->base = (char *)0x6ffffff000ULL; reject(v);
    v->base = (char *)0x7c00000000ULL; reject(v);
    reset();
}

static void timing(void)
{
    now = UINT32_MAX - 1500ULL; // Cross the millisecond counter rollover.
    struct file_view *v = view(small), *one = view(MiB), *sixteen = view(16 * MiB);
    void *addr = v->base;
    SIZE_T size = page;
    assert(release_gate(&addr, &size, MEM_RELEASE) == normal_release);
    size = 0;
    assert(release_gate(&addr, &size, MEM_COMMIT) == normal_release);
    addr = v->base + 1;
    assert(release_gate(&addr, &size, MEM_RELEASE) == normal_release);
    addr = v->base;
    assert(release_gate(&addr, &size, MEM_RELEASE) == STATUS_SUCCESS && size == small);
    size = 0;
    assert(release_gate(&addr, &size, MEM_RELEASE) == STATUS_MEMORY_NOT_ALLOCATED);
    assert(ios_fd_n == 1 && ios_fd_bytes == small);
    current = &other;
    take(one); take(sixteen);
    current = &game;
    now += 1999; ios_fd_drain(0);
    assert(!releases);
    now++; ios_fd_drain(0);
    assert(!one->size && !sixteen->size && releases == 2 && ios_fd_bytes == small);
    now += 600; ios_fd_drain(0);
    assert(find_view(addr, 0) == v && (get_page_vprot(addr) & VPROT_WRITE));
    now += 13400; ios_fd_drain(0); // The main thread may still be waiting after 16 seconds.
    assert(v->size == small && releases == 2);
    now += 55000; ios_fd_drain(0); // Still held across a long shader compile.
    assert(v->size == small && releases == 2);
    now += 108999; ios_fd_drain(0);
    assert(v->size == small);
    now++; ios_fd_drain(0);
    assert(!v->size && releases == 3);
    reset();
}

static void limits_and_reuse(void)
{
    SIZE_T held = 0;
    for (int i = 0; i < 64; ++i) take(view(small));
    struct file_view *extra = view(small);
    assert(!ios_fd_take(extra->base, &held) && ios_fd_bytes == 16 * MiB);
    ios_fd_drain(1);
    assert(releases == 1 && ios_fd_n == 63);
    take(extra);
    reset();
    struct file_view *early = view(small);
    take(early);
    for (int i = 0; i < 8; ++i) take(view(16 * MiB));
    ios_fd_drain(0);
    assert(releases == 1 && ios_fd_bytes == 112 * MiB + small && early->size == small);
    reset();
    for (int i = 0; i < 8; ++i) take(view(16 * MiB));
    assert(!ios_fd_take(view(small)->base, &held) && ios_fd_bytes == 128 * MiB);
    take(view(MiB)); // The original large-view path evicts on the next drain.
    ios_fd_drain(0);
    assert(releases == 1 && ios_fd_bytes == 113 * MiB);
    reset();
    struct file_view *v = view(small);
    take(v);
    current = &other;
    assert(!ios_fd_reuse(v->base, small, MEM_RESERVE));
    current = &game;
    assert(!ios_fd_reuse(v->base, small, MEM_COMMIT));
    assert(!ios_fd_reuse(v->base, small, MEM_RESERVE | MEM_REPLACE_PLACEHOLDER));
    unsigned enabled = atoi(getenv("MADEIRA_FREE_DELAY_REUSE"));
    assert(ios_fd_reuse(v->base, small, MEM_RESERVE) == enabled && releases == enabled);
    now += 180000; ios_fd_drain(0);
    assert(releases == 1);
    reset();
}

int main(void)
{
    reset();
    const char *delay = getenv("MADEIRA_FREE_DELAY_MS");
    if (!delay) {
        eligibility();
        timing();
        limits_and_reuse();
    } else {
        struct file_view *v = view(small), *large = view(MiB);
        int ms = atoi(delay);
        if (ms <= 0) {
            assert(!ideck_small_release_delay(v));
            reject(v); reject(large);
        } else {
            assert(ideck_small_release_delay(v) == ms);
            take(v); take(large);
            now += ms - 1; ios_fd_drain(0);
            assert(!releases);
            now++; ios_fd_drain(0);
            assert(releases == 2 && !ios_fd_bytes);
        }
    }
    return 0;
}
