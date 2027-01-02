// SPDX-License-Identifier: GPL-3.0-only
// Use the restored recorder, lazy builders and worker pool. Replace only the
// OS, Metal calls and lifetime plumbing, so CI need not have a hardware GPU.
#include <assert.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef int32_t LONG;
typedef int64_t LONG64;
typedef uint32_t ULONG, DWORD, UINT;
typedef uintptr_t obj_handle_t;
typedef pthread_mutex_t SRWLOCK;
typedef dispatch_semaphore_t HANDLE;
#define WINAPI
#define STDMETHODCALLTYPE
#define INFINITE 0xffffffffu
#define SRWLOCK_INIT PTHREAD_MUTEX_INITIALIZER
#define AcquireSRWLockExclusive(p) assert(!pthread_mutex_lock(p))
#define ReleaseSRWLockExclusive(p) assert(!pthread_mutex_unlock(p))
#define InterlockedIncrement(p) __atomic_add_fetch(p, 1, __ATOMIC_SEQ_CST)
#define InterlockedExchange(p,n) __atomic_exchange_n(p, n, __ATOMIC_SEQ_CST)
#define InterlockedCompareExchange(p,n,v) __sync_val_compare_and_swap(p, v, n)
#define InterlockedExchangeAdd64(p,n) __atomic_fetch_add(p, n, __ATOMIC_SEQ_CST)
#define InterlockedExchangeAdd InterlockedExchangeAdd64
#define MemoryBarrier() __sync_synchronize()
#define CreateSemaphoreA(p,n,m,q) dispatch_semaphore_create(n)
#define WaitForSingleObject(s,t) dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER)
#define ReleaseSemaphore(s,n,p) do {for (int j=0; j<(n); ++j) dispatch_semaphore_signal(s);} while(0)
#define Sleep(t) sched_yield()
#define NSAutoreleasePool_alloc_init() 0
#define d3d12_log(...) ((void)0)
#define mad_log_nserror(...) ((void)0)
#define mad_qpc() 1
#define mad_pso_lazy_on() 1
#define read_atomic(p) __atomic_load_n(p, __ATOMIC_ACQUIRE)
static int option, no_threads;
static LONG builds, held, inject, fails, g_pn_realize;
static LONG64 g_pt_realize;
#ifdef DECK_PSO_POLICY
#include "DeckPipelineBudget.h"
static int selective, legacy_warm, legacy_async;
#ifndef DECK_REAL_METAL
static int permit;
static _Atomic DWORD tick;
static DWORD mad_tick_ms(void) { return tick; }
#else
static DWORD mad_tick_ms(void) { return (DWORD)(deck_arch_now_ns()/1000000); }
#endif
struct madeira_ctl_args { uint32_t op, ret; };
static void MadeiraCtl(struct madeira_ctl_args *a) {
    assert(a->op == DeckPSOCanPrepare);
#ifdef DECK_REAL_METAL
    a->ret = deck_pso_sample().prepare;
#else
    a->ret = permit;
#endif
}
#endif
static int mad_cfg_int_pe(const char *s, int def) {
#ifdef DECK_PSO_POLICY
    if (!strcmp(s,"pso-selective")) return selective;
    if (!strcmp(s,"pso-warm")) return legacy_warm;
    if (!strcmp(s,"pso-async")) return legacy_async;
#endif
    return !strcmp(s,"pso-ahead") ? option : def;
}
static void NSObject_retain(obj_handle_t p) { assert(p==7); InterlockedIncrement(&held); }
static void NSObject_release(obj_handle_t p) { assert(p==7); InterlockedExchangeAdd(&held,-1); }

struct worker { DWORD (*main)(void *); void *arg; };
static void *start(void *arg) {
    struct worker w = *(struct worker *)arg;
    free(arg);
    w.main(w.arg);
    return NULL;
}
static HANDLE CreateThread(void *sa, int size, DWORD (*fn)(void *), void *arg, int flags, void *id) {
    if (no_threads) return NULL;
    struct worker *w = malloc(sizeof *w);
    *w = (struct worker){fn, arg};
    pthread_t t;
    assert(!pthread_create(&t, NULL, start, w));
    assert(!pthread_detach(t));
    return (HANDLE)1;
}
#define CloseHandle(h) ((void)0)

#ifdef DECK_PSO_POLICY
#define MAD_PSO_HAVE_EXTRA 1
#define MAD_LIST_HAS_LAZY_PSO 1u
#define MAD_LIST_HAS_M3_EDGE 4u
struct mad_pso_extra { obj_handle_t rp; int vd; };
#endif
struct mad_pso {
#include "state.h"
#ifdef DECK_PSO_POLICY
    struct mad_pso_extra extra;
    volatile LONG deck_ticket;
    LONG64 born_present;
    DWORD born_tick;
    unsigned char deck_depth_enabled;
    int has_tess, gs_lib;
#endif
    LONG refs;
    volatile LONG async_q;
    int is_compute, lz, has_vd, rp, vd, tess, tess_strip, gs_emu;
    obj_handle_t vs_fn, device_handle;
    SRWLOCK rlock;
};
#ifdef DECK_PSO_POLICY
static struct mad_pso_extra *mad_pso_extra_load(struct mad_pso *p) { return &p->extra; }
#endif
enum { MC_PSO = 1, MC_DRAW, MC_DRAW_INDEXED, MC_DRAW_INDIRECT, MC_DRAW_INDEXED_INDIRECT,
       MC_DISPATCH, MC_DISPATCH_INDIRECT };
struct mad_cmd { int kind; union { struct mad_pso *pso; } u; };
struct mad_list {
    int closed, recorded_generation;
    unsigned flags;
    struct { int generation; } *alloc;
    struct mad_cmd cmds[256];
    UINT ncmds;
};
typedef struct mad_pso ID3D12PipelineState;
typedef struct mad_list ID3D12CommandList, ID3D12GraphicsCommandList;
static struct mad_cmd *mad_list_push(struct mad_list *l, int k) {
    if (!l || l->closed || l->ncmds>=256) return NULL;
    struct mad_cmd *c = &l->cmds[l->ncmds++];
    c->kind=k;
    return c;
}
static ULONG pso_Release(struct mad_pso *p) {
    LONG remain=__atomic_sub_fetch(&p->refs,1,__ATOMIC_SEQ_CST);
    assert(remain>=1);
    return (ULONG)remain;
}
static int mad_lzlib_restore(struct mad_pso *p) { return 1; }
struct WMTComputePipelineInfo { obj_handle_t compute_function; };
static obj_handle_t build(int cs) {
    InterlockedIncrement(&builds);
    if (InterlockedExchange(&inject,0)) { InterlockedIncrement(&fails); return 0; }
    usleep(40);
    return cs ? 31 : 17;
}
#ifndef mad_new_render_pipeline
#define mad_new_render_pipeline(...) build(0)
#endif
#define MTLDevice_newComputePipelineState(...) build(1)
#include "builders.h"

static void ready(struct mad_pso *p, int compute) {
    *p=(struct mad_pso){.refs=1, .is_compute=compute, .lazy_cs=compute,
                        .lazy=!compute, .vs_fn=11, .device_handle=7};
    assert(!pthread_mutex_init(&p->rlock,NULL));
}
static void drained(struct mad_pso *p) {
    for(int i=0;i<5000 && read_atomic(&p->refs)>1;++i) usleep(500);
    assert(read_atomic(&p->refs)==1);
}
static void verify(struct mad_pso *p) {
    if (p->is_compute) assert(mad_cpso_realize(p)==31);
    else assert(mad_pso_realize(p)==17);
}
#ifndef DECK_PSO_FIXTURE
int main(int argc, char **argv) {
    assert(argc==3);
    option=atoi(argv[1]); no_threads=atoi(argv[2]);
#ifdef DECK_PSO_POLICY
    /* A depth-bounds draw uses the ordinary encoder, including when the
     * Metal 4 backend is active for the rest of the command list. */
    {
        struct mad_list l = {0};
        struct mad_pso normal = {.refs=1}, bounded = {.refs=1, .deck_depth_enabled=1};
        list_SetPipelineState(&l, &normal);
        assert(!(l.flags & MAD_LIST_HAS_M3_EDGE));
        list_SetPipelineState(&l, &bounded);
        assert(l.flags & MAD_LIST_HAS_M3_EDGE);
    }
#endif
    struct mad_pso *p=calloc(128,sizeof *p);
    for (int i=0;i<128;i++) ready(p+i,i&1);
    dispatch_apply(16,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t thread){
        struct mad_list l={0};
        ID3D12CommandList *list=&l;
        for (int i=0;i<256;i++) list_SetPipelineState(&l,&p[(i*13+thread*7)%128]);
        l.closed=1;
        mad_prebuild_lists(1,&list);
        for(int i=0;i<128;i++) verify(p+i);
    });
    for (int i=0;i<128;i++) { drained(p+i); assert(!pthread_mutex_destroy(&p[i].rlock)); }
    free(p);
    assert(read_atomic(&builds)==128);
    if(option && !no_threads) {
        for(int cs=0;cs<2;cs++) {
            struct mad_pso test;
            struct mad_list l={0};
            ready(&test,cs);
            InterlockedExchange(&inject,1);
            list_SetPipelineState(&l,&test);
            drained(&test);
            assert(!test.rps && !test.cps && (cs ? test.lazy_cs : test.lazy));
            verify(&test);
            assert(!pthread_mutex_destroy(&test.rlock));
        }
        assert(read_atomic(&fails)==2);
    }
    for(int i=0;i<5000 && read_atomic(&held);i++) usleep(500);
    assert(!read_atomic(&held) && !read_atomic(&g_pa_skips) && !read_atomic(&g_pso_lazy_failed));
    printf("PASS 4096 binds, 128 unique PSOs, ahead=%d, worker failure=%d\n",option,no_threads);
}
#endif
