/* SPDX-License-Identifier: GPL-3.0-only
 * Exercise the restored PE's actual snapshot pool, Reset and Release.
 * No Windows, GPU, or mock of the hand-off algorithm is required. */
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int LONG, HRESULT, D3D12_COMMAND_LIST_TYPE;
typedef uint32_t ULONG, UINT, UINT32;
typedef uint64_t UINT64;
typedef void *obj_handle_t;
typedef void ID3D12GraphicsCommandList7Vtbl, IID, ID3D12PipelineState;
typedef struct mad_list ID3D12GraphicsCommandList;
typedef struct mad_alloc {
    LONG refs, generation, recording;
} ID3D12CommandAllocator;
struct mad_cmd {
    unsigned stamp;
    unsigned *fx;
};
struct mad_resource {
    unsigned stamp;
};
#define STDMETHODCALLTYPE
#define D3D12_COMMAND_LIST_TYPE_BUNDLE 1
#define MAD_ROOT_PARAM_MAX 2
#define S_OK 0
#define MAD_FAIL(...) return -1
#define mad_pd_purge(l) ((void)(l))
#define list_SetPipelineState(l, pso) abort()
#define mad_list_wait_idle(l) abort()
#define mad_list_rings_rewind(l) assert(!(l)->nrings)
#define NSObject_release(_) abort()
#define InterlockedDecrement(p) __atomic_sub_fetch(p, 1, __ATOMIC_ACQ_REL)
#define InterlockedIncrement(p) __atomic_add_fetch(p, 1, __ATOMIC_ACQ_REL)
#define InterlockedExchangeAdd(p, n) __atomic_fetch_add(p, n, __ATOMIC_ACQ_REL)
#define ID3D12CommandAllocator_AddRef(a) InterlockedIncrement(&((a)->refs))
#define ID3D12CommandAllocator_Release(a) InterlockedDecrement(&((a)->refs))
#define SRWLOCK pthread_mutex_t
#define SRWLOCK_INIT PTHREAD_MUTEX_INITIALIZER
#define AcquireSRWLockExclusive(p) assert(!pthread_mutex_lock(p))
#define ReleaseSRWLockExclusive(p) assert(!pthread_mutex_unlock(p))
static LONG g_ring_chunks;
static int fail_alloc;
static void *checked_alloc(size_t count, size_t size) {
    return fail_alloc ? NULL : calloc(count, size);
}
#ifdef DECK_COMPACT
struct bcd_fx_frame {
    uint64_t data[18];
};
struct mad_rtvp {
    uint16_t level, slice, layers, plane;
};
#include "DeckCommands.h"
#endif
#define calloc checked_alloc
#include "Snapshot.h"
#undef calloc

enum { N = 96 };
static struct mad_resource resource;
static struct mad_list *make(struct mad_alloc *a, unsigned value) {
    struct mad_list *l = calloc(1, sizeof *l);
    l->closed = l->refs = 1;
    l->alloc = a;
    ID3D12CommandAllocator_AddRef(a);
    l->used = calloc(2, sizeof *l->used);
    l->used[0] = &resource;
    l->cmds = calloc(3, sizeof *l->cmds);
    l->cmds[0].stamp = value;
    l->cdata = calloc(4, sizeof *l->cdata);
    l->cdata[0] = ~value;
    l->nused = l->ncmds = l->ncdata = 1;
    l->ucap = 2;
    l->ccap = 3;
    l->cdcap = 4;
#ifdef DECK_COMPACT
    l->cmds[0].fx = ideck_cmd_append(&l->extra, sizeof(struct bcd_fx_frame));
    *l->cmds[0].fx = value;
#endif
    return l;
}
static void expect(struct mad_list *l, unsigned value) {
    assert(l->closed && l->nused == 1 && l->ncmds == 1 && l->ncdata == 1);
    assert(l->ucap == 2 && l->ccap == 3 && l->cdcap == 4);
#ifdef DECK_COMPACT
    assert(*l->cmds[0].fx == value);
#endif
    assert(l->used[0] == &resource && l->cmds[0].stamp == value && l->cdata[0] == ~value);
}
static void *exercise(void *arg) {
    struct mad_alloc a = {.refs = 1}, next = {.refs = 1};
    for (unsigned i = 0; i < 2000; i++) {
        unsigned value = i + (unsigned)(uintptr_t)arg;
        struct mad_list *l = make(&a, value);
        struct mad_list *job = mad_list_detach_snap(l);
        assert(job && job != l && a.refs == 3);
        expect(job, value);
        expect(l, value);
        assert(list_Reset(l, NULL, NULL) < 0);
        expect(l, value);
        if (i % 3 == 0) {
            mad_list_recycle_snap(job); /* worker first, then repeat */
            expect(l, value);
            assert(list_Release(l) == 0);
        } else if (i % 3 == 1) {
            assert(list_Release(l) == 0); /* caller first */
            expect(job, value);
            mad_list_recycle_snap(job);
        } else {
            assert(!list_Reset(l, &next, NULL));
            assert(!l->closed && !l->ncmds && !l->ncdata && !l->nused);
#ifdef DECK_COMPACT
            *(unsigned *)ideck_cmd_append(&l->extra, sizeof(struct bcd_fx_frame)) = ~value;
#endif
            if (l->ccap) l->cmds[0].stamp = ~value;
            if (l->ucap) l->used[0] = NULL;
            if (l->cdcap) l->cdata[0] = value;
            expect(job, value);
            mad_list_recycle_snap(job);
            assert(list_Release(l) == 0);
        }
        assert(a.refs == 1 && next.refs == 1 && !next.recording);
    }
    return NULL;
}
static void *finish(void *work) {
    struct mad_list **jobs = work;
    for (unsigned i = 0; i < N; ++i) {
        expect(jobs[i], i);
        mad_list_recycle_snap(jobs[i]);
    }
    return NULL;
}
int main(void) {
    struct mad_alloc a = {.refs = 1};
    struct mad_list *l = make(&a, 42);
    fail_alloc = 1;
    assert(!mad_list_detach_snap(l));
    expect(l, 42); /* synchronous fallback */
    assert(!list_Release(l) && a.refs == 1);
    fail_alloc = 0;
    struct mad_list *lists[N], *jobs[N];
    for (int i = 0; i < N; ++i) {
        lists[i] = make(&a, i);
        jobs[i] = mad_list_detach_snap(lists[i]);
    }
    pthread_t late;
    assert(!pthread_create(&late, NULL, finish, jobs));
    for (int i = N - 1; i >= 0; --i) {
        expect(lists[i], i);
        assert(!list_Release(lists[i]));
    }
    assert(!pthread_join(late, NULL));
    assert(g_snap_count == 64 && a.refs == 1);
    pthread_t workers[4];
    for (uintptr_t i = 0; i < 4; ++i)
        assert(!pthread_create(&workers[i], NULL, exercise, (void *)(i * 2000)));
    for (int i = 0; i < 4; ++i) assert(!pthread_join(workers[i], NULL));
    while (g_snap_head) {
        struct mad_list *s = g_snap_head;
        g_snap_head = s->snap_next;
        assert(!s->refs && !s->alloc);
        s->refs = 1;
        list_Release(s);
        --g_snap_count;
    }
    assert(!g_snap_count);
    puts("D3D12 repeated submission, pool churn, Reset and release checks passed");
}
