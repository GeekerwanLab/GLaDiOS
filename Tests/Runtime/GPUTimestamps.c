// SPDX-License-Identifier: GPL-3.0-only
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int LONG;
typedef int64_t LONG64;
typedef unsigned UINT, UINT32, D3D12_QUERY_TYPE;
typedef uint64_t UINT64, ULONG_PTR, obj_handle_t;
typedef struct mad_queryheap { struct { UINT Count; } desc; UINT64 results[8]; void *ts_cpu; obj_handle_t ts_buf; volatile LONG sw_ts_pending; int refs; } ID3D12QueryHeap;
typedef struct mad_resource { UINT64 *cpu; UINT64 size; int refs; obj_handle_t buffer; UINT64 buf_off; } ID3D12Resource;
typedef struct { UINT64 counters[11]; } D3D12_QUERY_DATA_PIPELINE_STATISTICS;
enum { D3D12_QUERY_TYPE_OCCLUSION, D3D12_QUERY_TYPE_BINARY_OCCLUSION, D3D12_QUERY_TYPE_TIMESTAMP,
       D3D12_QUERY_TYPE_PIPELINE_STATISTICS, MC_QUERY_END, MC_QUERY_RESOLVE };
struct mad_cmd {
    int kind;
    union { struct { ID3D12QueryHeap *heap; UINT type, index, count; ID3D12Resource *dst; UINT64 off; } query; } u;
};
typedef struct mad_list { struct mad_cmd cmds[16]; unsigned n; UINT32 flags; UINT64 ring_batch; } ID3D12GraphicsCommandList;
struct mad_ringchunk { UINT64 *cpu, buf, serial; };
struct mad_device {
    struct mad_vis_batch **vis_pending;
    unsigned vis_pending_cap, nvis_pending, nring_pool, ring_pool_cap;
    struct mad_ringchunk *ring_pool;
    void *m4life;
    int mtl4_record_guard;
    obj_handle_t mtl_queue, gpu_event;
};
struct mad_queue { struct mad_device *device; struct mad_vis_batch *vis; UINT64 open_cb, batches, open_ticket; LONG64 open_cb_waited_mtl4; UINT64 open_cb_gate_val; };
struct mad_pso { const char *vs_name; };
struct mad_exec {
    struct mad_queue *q;
    struct mad_list *l;
    struct mad_pso *pso;
    obj_handle_t cb, renc;
    int npend, fence_needed, f6_sync_needed, f6_list_start;
};
struct madeira_ctl_args { UINT64 op, ptr, len, ret; };
static LONG g_vis_begun, g_vis_resolved, g_vis_nonzero;
static int g_occlusion_visible, g_sd_state, g_fence_strict, g_upload_guard, g_desc_guard, g_ic_frames;
static int mode, reads, waits, ev_waits, encoders;
static obj_handle_t completed, next_buffer;
static UINT64 waited_serial;
static double gpu_times[8][2];

#define STDMETHODCALLTYPE
#define MAD_ARG_RING_BYTES 65536
#define MAD_LIST_HAS_M3_EDGE 4u
#define MAD_MTL4_VCB_HANDLE 0x4d34434200000001ull
#define mad_mtl4_ts_native_on() 0
#define mad_m4_stopped(d) ((void)(d), 0)
#define mad_m4_watch_m3(q, cb) ((void)(q), (void)(cb), 1)
#define mad_mtl4_sync_open_mtl3_gated(q, cb, g) ((void)(q), (void)(cb), (void)(g), (LONG64)0)
#define mad_mtl4_exec_query_end_hw(e, c) ((void)(e), (void)(c), 0)
#define mad_mtl4_exec_query_resolve_hw(e, c) ((void)(e), (void)(c), 0)
#define EnterCriticalSection(lock) ((void)0)
#define LeaveCriticalSection(lock) ((void)0)
static void NSObject_retain(obj_handle_t cb) { (void)cb; }
static void NSObject_release(obj_handle_t cb) { (void)cb; }
#define InterlockedIncrement(p) (++*(p))
#define InterlockedDecrement(p) (--*(p))
#define InterlockedExchangeAdd(p, n) (*(p) += (n))
#define qheap_AddRef(p) ((p)->refs++)
#define qheap_Release(p) ((p)->refs--)
#define ID3D12Resource_AddRef(p) ((p)->refs++)
#define ID3D12Resource_Release(p) ((p)->refs--)
#define d3d12_log(...) ((void)0)
#define mad_strict_cb_wait(...) ((void)0)
#define mad_ticket_new() 1
#define mad_batch_cb(queue) next_buffer
#define exec_end(e) (++encoders)
#define exec_flush_clear(e, n) (--(e)->npend)
static void mad_queue_flush(struct mad_queue *q);
static long long mad_cfg_int_pe(const char *key, long long fallback) {
    assert(!strcmp(key, "query-timestamps") && !fallback);
    return mode;
}
static UINT64 mad_qts_now_ns(void) { return 999; }
static struct mad_cmd *mad_list_push(struct mad_list *list, int kind) {
    assert(list->n < 16);
    struct mad_cmd *cmd = &list->cmds[list->n++];
    cmd->kind = kind;
    return cmd;
}
static void MTLCommandBuffer_waitUntilCompleted(obj_handle_t cb) { completed = cb; waits++; }
static void MTLSharedEvent_waitUntilSignaledValue(obj_handle_t ev, UINT64 val, UINT64 ms) {
    assert(ev != 0 && ms > 0);
    waited_serial = val;
    ev_waits++;
}
static void mad_ring_pool_put_chunks(struct mad_device *d, const struct mad_ringchunk *chunks, unsigned n) {
    (void)d; (void)chunks; (void)n;
}
static void MadeiraCtl(struct madeira_ctl_args *a) {
    struct { UINT64 cb; double start, end; } t;
    assert(a->op == 3 && a->len == sizeof t);
    memcpy(&t, (void *)a->ptr, sizeof t);
    assert(t.cb == completed && completed < 8);
    t.start = gpu_times[t.cb][0];
    t.end = gpu_times[t.cb][1];
    memcpy((void *)a->ptr, &t, sizeof t);
    a->ret = 1;
    reads++;
}
#include "gpu_queries.h"

static void mad_queue_flush(struct mad_queue *q) {
    mad_vis_flush(q, q->open_cb);
    q->open_cb = 0;
    q->batches++;
}

int main(void) {
    struct mad_device device = {0};
    struct mad_queue queue = { .device = &device, .open_cb = 1 };
    struct mad_list list = {0};
    struct mad_pso pso = {"OtherVS"};
    struct mad_exec e = {.q = &queue, .l = &list, .pso = &pso, .cb = 1};
    ID3D12QueryHeap heap = {.desc.Count = 8};
    UINT64 data[6] = {1, 1, 1, 1, 1, 1};
    ID3D12Resource dst = {data, sizeof data, 0};
    const UINT ts = D3D12_QUERY_TYPE_TIMESTAMP;
    for (mode = 0; mode <= 1; mode++) {
        g_qts_on = -1;
        list_EndQuery(&list, &heap, ts, 0);
        list_ResolveQueryData(&list, &heap, ts, 0, 2, &dst, 0);
        assert(!list.n && data[0] == (mode ? 999 : 0) && data[1] == (mode ? 1000 : 0));
    }
    g_qts_on = -1;
    g_occlusion_visible = 1; // Must not override timestamp values.
    list_EndQuery(&list, &heap, ts, 0);
    list_EndQuery(&list, &heap, ts, 1);
    list_ResolveQueryData(&list, &heap, ts, 0, 2, &dst, 8);
    assert(list.n == 3 && list.cmds[0].kind == MC_QUERY_END && list.cmds[2].kind == MC_QUERY_RESOLVE);
    exec_query_end(&e, &list.cmds[0]);
    next_buffer = 2;
    ideck_benchmark_boundary(&e);
    assert(!encoders); // Ordinary draw.
    pso.vs_name = "MainBenchmarkVS";
    queue.vis->active = 1;
    ideck_benchmark_boundary(&e);
    assert(!encoders); // Don't break an occlusion query.
    queue.vis->active = 0;
    next_buffer = 0;
    ideck_benchmark_boundary(&e);
    assert(!encoders && queue.open_cb == 1); // Metal allocation failed.
    next_buffer = 2;
    ideck_benchmark_boundary(&e);
    assert(encoders == 1 && e.cb == 2 && queue.open_cb == 2 && list.ring_batch == 2);
    ideck_benchmark_boundary(&e);
    assert(encoders == 1 && !waits && !reads);
    exec_query_end(&e, &list.cmds[1]);
    exec_query_resolve(&e, &list.cmds[2]);
    mad_queue_flush(&queue);
    assert(!waits && !reads && heap.refs == 3 && dst.refs == 1 && heap.sw_ts_pending == 2 && data[1] == 1000 && data[2] == 1);
    gpu_times[1][0] = 1.0; gpu_times[1][1] = 1.5;
    gpu_times[2][0] = 1.5; gpu_times[2][1] = 1.625;
    mad_vis_retire_ex(&device, 2, 0); // Even early fences need the GPU measurement.
    assert(waits == 2 && reads == 2 && !heap.refs && !dst.refs && !heap.sw_ts_pending && !device.nvis_pending);
    assert(data[0] == 999 && data[1] == 1500000000 && data[2] == 1625000000);
    // Resolve before and after reusing a slot. Two markers in a normal batch
    // have the same Metal completion time and share one read.
    queue.open_cb = 3;
    exec_query_resolve(&e, &list.cmds[2]);
    exec_query_end(&e, &list.cmds[0]);
    exec_query_end(&e, &list.cmds[1]);
    list_ResolveQueryData(&list, &heap, ts, 0, 2, &dst, 24);
    exec_query_resolve(&e, &list.cmds[3]);
    mad_queue_flush(&queue);
    gpu_times[3][0] = 1.625; gpu_times[3][1] = 1.75;
    mad_vis_retire_ex(&device, 3, 1);
    assert(reads == 3 && data[1] == 1500000000 && data[2] == 1625000000);
    assert(data[3] == 1750000000 && data[4] == data[3] && data[5] == 1);
    assert(!heap.refs && !dst.refs && !heap.sw_ts_pending && !g_vis_resolved && !g_vis_nonzero);
    gpu_times[3][1] = NAN;
    assert(!ideck_gpu_end_ns(3));
    gpu_times[3][1] = 1;
    assert(!ideck_gpu_end_ns(3));
    // Visibility results still use the original path without reading a timestamp.
    queue.open_cb = 4;
    list.cmds[0].u.query.type = D3D12_QUERY_TYPE_BINARY_OCCLUSION;
    exec_query_begin(&e, &list.cmds[0]);
    exec_query_end(&e, &list.cmds[0]);
    list_ResolveQueryData(&list, &heap, D3D12_QUERY_TYPE_BINARY_OCCLUSION, 0, 1, &dst, 0);
    exec_query_resolve(&e, &list.cmds[4]);
    mad_queue_flush(&queue);
    mad_vis_retire_ex(&device, 4, 0);
    assert(g_vis_begun == 1 && g_vis_resolved == 1 && data[0] == 1);
    assert(waits == 3 && reads == 5 && !heap.refs && !dst.refs);
    // Metal 4 occlusion batches retire in FIFO serial order via shared event.
    device.gpu_event = 9;
    data[0] = 0;
    exec_query_begin(&e, &list.cmds[0]);
    exec_query_end(&e, &list.cmds[0]);
    exec_query_resolve(&e, &list.cmds[4]);
    mad_vis_flush_mtl4(&queue, 42);
    assert(device.nvis_pending == 1 && !queue.vis);
    mad_vis_retire_serial(&device, 41, 1);
    assert(device.nvis_pending == 1 && !ev_waits);
    mad_vis_retire_serial(&device, 42, 1);
    assert(!device.nvis_pending && ev_waits == 1 && waited_serial == 42 && data[0] == 1);
    assert(g_vis_begun == 2 && g_vis_resolved == 2 && !heap.refs && !dst.refs);
    free(device.vis_pending);
    puts("D3D12 timestamp modes, GPU boundaries, readback and query reuse passed");
}
