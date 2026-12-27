// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// PE control flow is extracted from the restored C source by run.py.
// Win32, the command payloads and Metal are simulated. No GPU is needed.
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <os/lock.h>
#ifdef NDEBUG
#error Tests require assertions
#endif

typedef int32_t LONG, INT32;
typedef int64_t LONG64;
typedef uint32_t DWORD, UINT, UINT32;
typedef uint64_t UINT64, obj_handle_t;
typedef uintptr_t ULONG_PTR;
typedef uint8_t UINT8;
typedef os_unfair_lock SRWLOCK;
#define InitializeSRWLock(p) (*(p)=(os_unfair_lock)OS_UNFAIR_LOCK_INIT)
#define AcquireSRWLockExclusive os_unfair_lock_lock
#define ReleaseSRWLockExclusive os_unfair_lock_unlock
#define EnterCriticalSection(p) ((void)(++*(p)))
#define LeaveCriticalSection(p) assert((*(p))-- > 0)
#define InterlockedIncrement(p) __atomic_add_fetch((p),1,__ATOMIC_SEQ_CST)
#define InterlockedDecrement(p) __atomic_sub_fetch((p),1,__ATOMIC_SEQ_CST)
#define InterlockedIncrement64 InterlockedIncrement
#define InterlockedExchange(p,n) __atomic_exchange_n((p),(n),__ATOMIC_SEQ_CST)
#define InterlockedExchange64 InterlockedExchange
#define InterlockedExchangeAdd64(p,n) __atomic_fetch_add((p),(n),__ATOMIC_SEQ_CST)
static LONG InterlockedCompareExchange(volatile LONG *p,LONG n,LONG expected) {
    __atomic_compare_exchange_n(p,&expected,n,0,__ATOMIC_SEQ_CST,__ATOMIC_SEQ_CST);
    return expected;
}
#define MAD_MTL4_MULTI_LIST_MAX 48u
#define MAD_MTL4_MULTI_SEG_MAX 256u
#define MAD_EB_ALIGN(n) (((n)+15u)&~(size_t)15u)
#define BCD_FX_TAG 0xbc170000u
enum { WMTStoreActionUnknown=99, MC_QUERY_END, MC_QUERY_RESOLVE, MC_BCD_FX, MC_DRAW, MC_DRAW_INDEXED,
       MC_DRAW_INDIRECT, MC_DRAW_INDEXED_INDIRECT, D3D12_QUERY_TYPE_TIMESTAMP };
enum WMTCommandBufferStatus { WMTCommandBufferStatusCommitted=2, WMTCommandBufferStatusCompleted=4,
                              WMTCommandBufferStatusError=5 };
struct WMTRenderPassInfo { struct { UINT64 texture; UINT store_action; } colors[8],depth,stencil; };
struct wmtcmd_base { UINT type; union { void *ptr; } next; };
#include "requests.inc"
enum WMTPixelFormat { RGBA = 1 };
struct bcd_wmt_info {
    struct {
        unsigned color_format, depth_format, motion_format, output_format;
        unsigned input_width, input_height, output_width, output_height;
        int auto_exposure, input_content_properties_enabled, requires_synchronous_initialization;
        float input_content_min_scale, input_content_max_scale;
    } base;
    unsigned output_motion, jittered, mask_format;
};
struct bcd_wmt_props {
    struct {
        unsigned input_content_width, input_content_height, reset, depth_reversed;
        float jitter_offset_x, jitter_offset_y, motion_vector_scale_x, motion_vector_scale_y, pre_exposure;
    } base;
    obj_handle_t mask;
};
struct bcd_fx_cache {
    SRWLOCK lock; int has_frame;
    obj_handle_t scaler;
    struct bcd_wmt_info descriptor;
};
struct mad_device {
    struct mad_m4_life *m4life;
    struct bcd_fx_cache bcd_fx;
    struct mad_mhret { obj_handle_t heap; UINT64 serial; void *mem; obj_handle_t obj; } *mhret;
    unsigned nmhret,mhret_cap;
    LONG device_lost,mtl4_m3_open,mtl4_m3_busy,mtl4_faulted,mtl4_fault_dumped,resset_dirty;
    LONG mtl4_rec_fail,mtl4_rec_ok,mtl4_batches_ok,mtl4_batches_fb,mtl4_not_ready;
    LONG mtl4_sw_abort,mtl4_sw_ts,mtl4_sw_fx,mtl4_sw_gstess,mtl4_sw_other,mtl4_handoffs;
    LONG64 gpu_serial,gpu_serial_committed,gpu_serial_failed,mtl4_sw_wait_ns;
    LONG64 mtl3_last_serial,mtl4_last_serial,mtl4_waited_mtl3,mtl3_waited_mtl4;
    int mtl4_ready_only,mtl4_record_guard,fence_lock,heap_lock,nvis_pending,mtl4_active;
    UINT64 mtl_device,mtl_queue,mtl4_queue,gpu_event,resset;
};
struct mad_rp_carry { obj_handle_t renc; };
struct mad_list {
    int closed,recorded_generation,detached,is_snap,nrings;
    struct {int generation;} *alloc;
    unsigned ncmds;
    UINT64 ring_batch;
    const char *script;
    unsigned refs;
};
typedef struct mad_list ID3D12CommandList;
typedef struct mad_queue {
    struct mad_device *device;
    struct mad_m4_batch *m4_open_batch;
    struct mad_rp_carry *rp_carry;
    struct {int active;} *vis;
    ID3D12CommandList *const *rp_lists;
    const struct mad_list *rp_next;
    UINT rp_nlists,rp_idx;
    UINT64 last_serial,batch_serial[64],batches,open_cb,executed,rejected;
    UINT64 pending[16],pending_serial[16],open_ticket,open_cmds;
    unsigned open_lists,npending;
    int type,f6_npend,nring_parked,wbi_flush,submit_lock;
    LONG64 open_cb_waited_mtl4;
} ID3D12CommandQueue;
struct madeira_ctl_args {UINT32 op,ret; UINT64 ptr,len;};
struct mad_eb { struct mad_mtl4_rec mtl4_rec; };
struct mad_cmd { int kind; struct { struct { int type; } query; } u; };
enum { MAX_CB=8200, RESOURCE=100000, OLD=90000, NEW=90001, MAX_REF=2048 };
static struct mad_device dev;
static struct mad_eb eb;
static struct mad_queue qa,qb;
static struct {
    int refs,committed,status;
    unsigned n;
    UINT64 signal;
    char bytes[320];
} cb[MAX_CB];
static struct {
    unsigned made,committed,attempt,unres,released,encoded,scales,stale,cb_waits;
    unsigned m4,tokens,cancel,fin,tries,issued,emergency;
    UINT64 completed,lookup_missing,feedback_error;
    int accept,split,force_full,interleave,multi,failures,bad_index,malformed,fail_pages,fail_alloc;
    int no_feedback,no_status,partial,old_released,drop,force_abort,fail_commit;
    unsigned char released_once[MAX_REF],unres_once[MAX_REF];
    UINT64 active,active_cb;
    char submitted[20000];
    unsigned n;
    DWORD clock_ms;
} spy;
static int g_sd_state,g_desc_guard,g_fence_strict,g_gpu_sync,g_ic_frames,g_upload_guard,g_sd_gpu_syncs;
static int g_capture_on,g_mtl4_any_active=1;
static UINT64 g_cap_bytes;
static void NSObject_retain(obj_handle_t o) {
    if (o<MAX_CB) { assert(o && o<=spy.made); cb[o].refs++; }
    else assert(o>=RESOURCE);
}
static void NSObject_release(obj_handle_t o) {
    if (o==OLD) { assert(!spy.old_released++); return; }
    if (o<MAX_CB) { assert(o && o<=spy.made && cb[o].refs>0); cb[o].refs--; return; }
    assert(o>RESOURCE && o<RESOURCE+MAX_REF && !dev.fence_lock && !dev.heap_lock);
    unsigned i=(unsigned)(o-RESOURCE);
    assert(!spy.released_once[i]++ && spy.unres_once[i]==i%2);
    spy.released++;
}
static void mad_unresident(struct mad_device *d,obj_handle_t o) {
    assert(d==&dev && !d->fence_lock && !d->heap_lock && o>RESOURCE && o<RESOURCE+MAX_REF);
    unsigned i=(unsigned)(o-RESOURCE);
    assert(i%2 && !spy.unres_once[i]++ && !spy.released_once[i]);
    spy.unres++;
}
static enum WMTCommandBufferStatus MTLCommandBuffer_status(obj_handle_t h) {
    assert(!dev.fence_lock && cb[h].refs>0 && cb[h].committed);
    return cb[h].status;
}
static bool fail(int at) {
    if (spy.failures && spy.bad_index==at) { spy.failures--; return true; }
    return false;
}
static obj_handle_t MTLCommandQueue_commandBuffer(obj_handle_t queue) {
    assert(queue==dev.mtl_queue && !dev.fence_lock);
    spy.attempt++;
    if (fail(-1)) return 0;
    assert(spy.made+1<MAX_CB);
    return ++spy.made;
}
static void MTLCommandBuffer_encodeWaitForEvent(obj_handle_t h,obj_handle_t ev,UINT64 val) {
    assert(h && ev==dev.gpu_event && val==(UINT64)dev.mtl4_last_serial && dev.mtl4_m3_open>0);
    spy.cb_waits++;
}
static void MTLCommandBuffer_encodeSignalEvent(obj_handle_t h,obj_handle_t ev,UINT64 val) {
    assert(h && ev==dev.gpu_event && val==(UINT64)dev.gpu_serial && dev.fence_lock && !cb[h].signal);
    cb[h].signal=val;
}
static void append(char c) {
    assert(spy.n+1<sizeof spy.submitted);
    spy.submitted[spy.n++]=c;
}
static void MTLCommandBuffer_commit(obj_handle_t h) {
    assert(dev.fence_lock && !spy.active && cb[h].refs && !cb[h].committed++ && cb[h].signal);
    for (unsigned i=0;i<cb[h].n;i++) append(cb[h].bytes[i]);
    cb[h].status=spy.no_status ? WMTCommandBufferStatusCommitted : WMTCommandBufferStatusCompleted;
    spy.committed++;
    if (!spy.no_status) spy.completed=cb[h].signal;
}
static obj_handle_t encoder(obj_handle_t h) {
    assert(h && !spy.active && cb[h].refs && !cb[h].committed && cb[h].n<sizeof cb[h].bytes);
    if (fail((int)cb[h].n)) return 0;
    spy.active_cb=h;
    return spy.active=h+1;
}
static void encode(obj_handle_t enc,struct wmtcmd_base *c,char k) {
    assert(enc==spy.active && enc && c && !c->next.ptr && c->type==(unsigned)k);
    obj_handle_t h=spy.active_cb;
    cb[h].bytes[cb[h].n++]=k;
    spy.encoded++;
}
#define MTLCommandBuffer_renderCommandEncoder(h,r) encoder(h)
#define MTLCommandBuffer_computeCommandEncoder(h,c) encoder(h)
#define MTLCommandBuffer_blitCommandEncoder(h) encoder(h)
static obj_handle_t (MTLCommandBuffer_renderCommandEncoder)(obj_handle_t h,struct WMTRenderPassInfo *rp) {
    assert(rp->colors[0].texture);
    return encoder(h);
}
static obj_handle_t (MTLCommandBuffer_computeCommandEncoder)(obj_handle_t h,bool concurrent) {
    assert(concurrent);
    return encoder(h);
}
static obj_handle_t (MTLCommandBuffer_blitCommandEncoder)(obj_handle_t h) { return encoder(h); }
static void MTLRenderCommandEncoder_encodeCommands(obj_handle_t h,struct wmtcmd_base *p) { encode(h,p,'R'); }
static void MTLComputeCommandEncoder_encodeCommands(obj_handle_t h,struct wmtcmd_base *p) { encode(h,p,'C'); }
static void MTLBlitCommandEncoder_encodeCommands(obj_handle_t h,struct wmtcmd_base *p) { encode(h,p,'B'); }
static void MTLCommandEncoder_endEncoding(obj_handle_t h) { assert(spy.active==h); spy.active=0; }
static obj_handle_t MTLDevice_newTemporalScaler(obj_handle_t d,const void *desc) {
    assert(d==dev.mtl_device && ((const struct bcd_wmt_info *)desc)->base.output_width==640);
    spy.scales++;
    return fail(-2) ? 0 : NEW;
}
static void MTLCommandBuffer_encodeTemporalScale(obj_handle_t h,obj_handle_t scaler,
    obj_handle_t a,obj_handle_t out,obj_handle_t depth,obj_handle_t motion,obj_handle_t exposure,
    obj_handle_t extra,const void *props) {
    assert(a==1 && out==2 && depth==3 && motion==4 && exposure==5 && !extra);
    assert(((const struct bcd_wmt_props *)props)->mask==6 && h && cb[h].refs);
    if (scaler!=NEW) spy.stale++;
    cb[h].bytes[cb[h].n++]='F';
}
static void complete_m4(UINT64 serial) {
    assert(dev.fence_lock && serial==(UINT64)dev.gpu_serial);
    spy.m4++;
    if (!spy.no_feedback) spy.completed=serial;
    append('4');
}
static void MadeiraCtl(struct madeira_ctl_args *a) {
    if (a->op==63) {
        struct mad_mtl4_feedback_req *f=(void *)(uintptr_t)a->ptr;
        assert(!dev.fence_lock && f->queue_handle==dev.mtl4_queue);
        if (!spy.no_feedback && f->lookup_serial && f->lookup_serial!=spy.lookup_missing) {
            f->lookup_found=1;
            if (f->lookup_serial==spy.feedback_error) f->lookup_error_code=-17;
        }
        a->ret=1;
    } else if (a->op==61 || a->op==58) {
        struct mad_mtl4_wmt_batch *r=(void *)(uintptr_t)a->ptr;
        assert(r->queue_handle==dev.mtl4_queue && r->segment_count && r->flags==0x50u);
        if (a->op==61) {
            assert(!dev.fence_lock);
            if (spy.interleave) dev.mtl4_m3_open++;
            a->ret=spy.accept && !spy.force_full ? ++spy.tokens : 0;
        } else {
            assert(dev.fence_lock);
            if (spy.partial) r->out_completion_serial=77;
            else if (spy.accept) { complete_m4(r->signal_value); a->ret=1; }
        }
    } else {
        struct mad_mtl4_commit_prepared_req *r=(void *)(uintptr_t)a->ptr;
        assert(a->op==62 && r->prepared_token==spy.tokens);
        if (r->flags&1u) { assert(!spy.interleave || !dev.fence_lock); spy.cancel++; }
        else if (spy.fail_commit) return;
        else { complete_m4(r->signal_value); spy.fin++; }
        a->ret=1;
    }
}
#define mad_mtl4_split_submit_on() (spy.split)
#define mad_mtl4_now_ns_pe() 1ull
#define MTLSharedEvent_signaledValue(e) (spy.completed)
#define mad_m4_trace_push_locked(...) assert(dev.fence_lock)
#define mad_m4_trace_dump_locked(...) assert(dev.fence_lock)
#define mad_ring_unpark(...) abort()
#define mad_vis_retire_serial(...) abort()
#define mad_vis_flush(...) assert(dev.fence_lock)
#define mad_vis_flush_mtl4(...) assert(dev.fence_lock)
#define mad_ticket_commit(...) abort()
#define mad_ug_gpu_copy(...) abort()
#define mad_cbmeta_put(...) ((void)0)
#define mad_queue_revive(d) assert((d)==&dev)
#define mad_grow(...) (abort(),0)
#define mad_fault_info_on() 0
#define MTLResidencySet_commit(e) assert((e)==dev.resset)
#define f6_join(q) ((q)->f6_npend=0)
#define mad_rolling_retire_on() 1
#define mad_eb_cur() (&eb)
#define mad_eb_flush_cur(...) ((void)0)
#define mad_eb_repoint(...) abort()
#define mad_mtl4_wmt_op_ok(kind,op) ((void)(kind), !spy.force_abort)
#define mad_eb_size(...) (spy.malformed ? 0u : sizeof(struct wmtcmd_base))
#define mad_tick_ms() spy.clock_ms
#define Sleep(n) (spy.clock_ms+=(n))
static void d3d12_log(const char *format,...) { (void)format; }
static void mad_queue_retire_pending(struct mad_queue *q,int rolling) {
    assert(rolling);
    for (unsigned i=0;i<q->npending;i++) NSObject_release(q->pending[i]);
    q->npending=0;
}
static void *checked_malloc(size_t n);
static void *checked_realloc(void *p,size_t n);
#define malloc checked_malloc
#define realloc checked_realloc
#include "logic.inc"
#undef malloc
#undef realloc
static void *checked_malloc(size_t n) {
    if (n==sizeof(struct mad_m4_batch) && spy.fail_pages) { spy.emergency++; return NULL; }
    return malloc(n);
}
static void *checked_realloc(void *p,size_t n) { return spy.fail_alloc ? NULL : realloc(p,n); }
#define mad_mtl4_cmd_needs_mtl3_state_d(d,c,...) ((c)->kind=='M')
#define mad_mtl4_cmd_is_gpu_work(c) ((c)->kind!='M')
#define mad_ring_park(...) abort()
#define mad_ring_share_on() 0
#define exec_end(e) ((void)0)
#define exec_flush_clear(...) abort()
#define mad_skin_end(e) abort()
static struct mad_mtl4_fx_temporal_seg fx={.color_tex=1,.output_tex=2,.depth_tex=3,.motion_tex=4,
    .exposure_tex=5,.mask_tex=6,.input_width=320,.output_width=640};
static void record(struct mad_mtl4_rec *r,char op) {
    struct WMTRenderPassInfo rp={0};
    rp.colors[0].texture=1;
    unsigned kind=op=='R'?0:op=='C'?1:op=='B'?2:op=='F'?MAD_MTL4_SEG_FX_TEMPORAL:7;
    obj_handle_t enc=mad_mtl4_rec_open(r,kind,kind==1 ? 2:0,kind==0 ? &rp:NULL);
    if (!enc) return;
    if (op=='F') {r->segs[r->cur_seg].head=(void *)&fx; return;}
    struct wmtcmd_base cmd={.type=(unsigned)op};
    mad_mtl4_rec_push(r,enc,(int)kind,&cmd);
}
static void mad_exec_list(struct mad_queue *q,struct mad_list *l,obj_handle_t buffer) {
    struct mad_eb *m4_eb=&eb;
    int m4_mode=buffer==MAD_MTL4_VCB_HANDLE,m4_in_mtl3=0;
    unsigned m4_handoffs=0;
    struct {int npend,sk,fence_needed,f6_sync_needed,f6_list_start,f6_enc_synced; UINT64 cb,vis_prev;} e={.cb=buffer};
    for (unsigned i=0;i<l->ncmds;i++) {
        struct mad_cmd x={.kind=l->script[i]},*c=&x;
#include "handoff.inc"
        if (e.cb==MAD_MTL4_VCB_HANDLE) {
            record(&eb.mtl4_rec,(char)c->kind);
            if (!i) for (unsigned k=0;k<l->refs;k++) {
                unsigned id=++spy.issued;
                mad_es_release_ex(RESOURCE+id,id%2);
            }
        } else {
            assert(e.cb && cb[e.cb].refs && !cb[e.cb].committed);
            cb[e.cb].bytes[cb[e.cb].n++]=(char)c->kind;
        }
    }
}
#define NSAutoreleasePool_alloc_init() 0
static struct mad_eb *mad_es_begin(void) { return &eb; }
#define mad_es_finish(b) assert(!(b)->mtl4_rec.recording)
#define mad_mtl4_multi_list_on() spy.multi
#define mad_m4_rp_carry_on() 0
#define mad_rs_on() 0
#define mad_tick() 0
#define mad_rs_step(which,t) ((void)*(t))
#define mad_sync_diag_load() abort()
#define mad_prebuild_lists(...) ((void)0)
#define mad_mtl4_list_eligible(q,l) ((l) && (l)->script[0]!='3')
#define mad_rp_close(q) assert(!(q)->rp_carry->renc)
#define mad_rp_next(...) NULL
#define mad_strict_cb_wait(...) abort()
#define mad_ticket_new() 0
#define mad_strict_drain(...) abort()
#define mad_capture_drain(...) abort()
#include "run.inc"

static void begin_case(void) {
    memset(&spy,0,sizeof spy);
    memset(&dev,0,sizeof dev);
    memset(&qa,0,sizeof qa);
    memset(&qb,0,sizeof qb);
    memset(cb,0,sizeof cb);
    dev.m4life=mad_m4_life_new();
    assert(dev.m4life);
    dev.mtl_device=1; dev.mtl_queue=2; dev.mtl4_queue=3; dev.gpu_event=4; dev.resset=5;
    dev.mtl4_record_guard=dev.mtl4_ready_only=dev.mtl4_active=1;
    dev.gpu_serial=dev.gpu_serial_committed=spy.completed=100;
    qa.device=qb.device=&dev;
    InitializeSRWLock(&dev.bcd_fx.lock);
}
static void end_case(void) {
    assert(!dev.fence_lock && !dev.heap_lock && !qa.submit_lock && !qb.submit_lock);
    assert(!dev.mtl4_m3_open && !qa.open_cb && !qb.open_cb);
    assert(!eb.mtl4_rec.batch && !eb.mtl4_rec.recording && !eb.mtl4_rec.nseg);
    mad_mtl4_rec_free(&eb.mtl4_rec);
    mad_queue_retire_pending(&qa,1); mad_queue_retire_pending(&qb,1);
    assert(mad_m4_drain(&dev,3));
    assert(!dev.m4life && spy.tokens==spy.fin+spy.cancel);
    assert(spy.released==spy.issued && spy.unres==(spy.issued+1)/2);
    for (unsigned i=1;i<=spy.made;i++) assert(!cb[i].refs);
}
static struct mad_list script(const char *ops,unsigned refs) {
    return (struct mad_list){.closed=1,.script=ops,.ncmds=(unsigned)strlen(ops),.refs=refs};
}
static void issue(struct mad_queue *q,const char *ops,unsigned refs) {
    struct mad_list l=script(ops,refs),*p=&l;
    mad_ecl_run(q,1,&p);
}
static void ordinary(struct mad_queue *q) {
    assert(mad_mtl4_open_mtl3_cb(q));
    mad_queue_flush(q);
}
static void replay(const char *name,const char *ops,int at,int failures,bool reuse,bool stale) {
    begin_case();
    if (stale) { dev.bcd_fx.scaler=OLD; dev.bcd_fx.descriptor.base.output_width=1280; }
    if (reuse) { issue(&qa,"3",0); assert(qa.open_cb); }
    spy.bad_index=at; spy.failures=failures;
    issue(&qa,ops,1);
    int fatal=failures>1;
    assert(!spy.stale && !spy.active && !spy.released);
    assert(!spy.failures && !!dev.device_lost==fatal);
    assert(qa.open_lists==!fatal && qa.open_cmds==(fatal?0:strlen(ops)));
    assert(qa.rejected==(unsigned)fatal && qa.executed==(unsigned)(!fatal+reuse));
    assert(!!qa.open_cb==!fatal && !spy.m4 && spy.committed==reuse);
    mad_queue_flush(&qa);
    assert(spy.committed==(unsigned)(reuse+!fatal));
    if (reuse) assert(spy.submitted[0]=='3');
    assert(!strcmp(spy.submitted+reuse,fatal?"":ops));
    assert(dev.m4life->retries==!!failures && dev.m4life->recovered==(failures==1));
    printf("REPLAY case=%s failures=%d input=%s committed=%s rejected=%llu stale=%u retries=%d\n",
           name,failures,ops,spy.submitted,(unsigned long long)qa.rejected,spy.stale,dev.m4life->retries);
    end_case();
}
static void replay_cases(void) {
    replay("mixed","RCBRCB",0,0,0,0);
    replay("reuse","BCR",0,0,1,0);
    replay("fx","RFB",0,0,0,0);
    for (int n=1;n<=2;n++) {
        replay("missing_cb","RCB",-1,n,0,0);
        replay("missing_render","BRC",1,n,0,0);
        replay("missing_compute","RCB",1,n,0,0);
        replay("missing_blit","CBR",1,n,0,0);
        replay("missing_scaler","RFB",-2,n,0,0);
        replay("stale_scaler","RFB",-2,n,0,1);
        replay("first","RCB",0,n,0,0);
        replay("last","RFB",2,n,0,0);
    }
    for (int mode=0;mode<4;mode++) {
        begin_case();
        spy.malformed=mode==0;
        spy.fail_alloc=mode==1;
        spy.accept=1;
        spy.force_abort=mode==3;
        issue(&qa,mode==2?"?":"R",1);
        mad_queue_flush(&qa);
        if (mode==3) assert(!dev.device_lost && !strcmp(spy.submitted,"R"));
        else assert(dev.device_lost && !spy.n && qa.rejected==1 && !qa.executed);
        end_case();
    }
    for (int fail=0;fail<3;fail++) {
        begin_case();
        spy.multi=1; spy.bad_index=3; spy.failures=fail;
        struct mad_list a=script("RB",1), b=script("CB",1), c=script("3",0);
        struct mad_list *lists[]={&a,&b,&c};
        mad_ecl_run(&qa,3,lists);
        mad_queue_flush(&qa);
        if (fail<2) assert(!strcmp(spy.submitted,"RBCB3") && qa.executed==3 && !qa.rejected);
        else assert(!spy.n && !qa.executed && qa.rejected==3 && dev.device_lost);
        end_case();
    }
    for (int accept=0;accept<2;accept++) {
        begin_case();
        spy.accept=accept;
        issue(&qa,"RBMCB",1);
        mad_queue_flush(&qa);
        assert(!strcmp(spy.submitted,accept?"4M4":"RBMCB") && qa.executed==1 && !qa.rejected);
        assert(dev.mtl4_handoffs==1);
        end_case();
    }
    puts("PASS replay controls=3 transient=8 terminal=8 invalid_or_aborted=4 multi=3 split=2");
}
static void lifetime(unsigned b_first,int route,int oom) {
    begin_case();
    spy.fail_pages=oom;
    /* In mode 0 keep the actual replay CB open while B commits. In modes
     * 1..3 hold the M4 recording and let B go ahead of the final admission. */
    if (!route) issue(&qa,"RCB",257);
    else {
        assert(mad_m4_start(&qa,&eb.mtl4_rec));
        record(&eb.mtl4_rec,'B');
        for (unsigned i=1;i<=257;i++) {
            if (i%2) mad_es_release_ex(RESOURCE+i,1);
            else mad_mtl4_rec_retain_def(&eb.mtl4_rec,RESOURCE+i);
            spy.issued++;
        }
    }
    assert(!spy.released && !spy.unres);
    for (unsigned i=0;i<b_first;i++) ordinary(&qb);
    assert(!spy.released && !spy.unres);
    /* Simulate a CPU which moved the shared event past several submits.
     * Neither the M3 command buffer nor the M4 feedback is complete yet. */
    spy.no_status=spy.no_feedback=1;
    if (route) {
        spy.accept=1; spy.split=route>=2; spy.force_full=route==3;
        assert(mad_m4_finish(&qa,&eb.mtl4_rec)==MAD_M4_POSTED);
    } else mad_queue_flush(&qa);
    UINT64 actual=qa.last_serial;
    assert(actual && dev.m4life->head->serial==actual && !spy.unres && !spy.released);
    spy.completed=actual+1024;
    spy.no_status=0;
    for (int k=0;k<4;k++) ordinary(&qb);
    assert(!spy.unres && !spy.released);
    if (!route) cb[qa.pending[0]].status=WMTCommandBufferStatusCompleted;
    spy.no_feedback=0;
    mad_m4_collect(&dev,0);
    assert(spy.released==257 && spy.unres==129 && !dev.m4life->receipts);
    if (oom) assert(dev.m4life->emergency>=9);
    printf("RETIRE path=%d other=%u oom=%d actual=%llu before_submit=0 before_proof=0 released=%u unres=%u\n",
          route,b_first,oom,(unsigned long long)actual,spy.released,spy.unres);
    end_case();
}
static void lifetime_cases(void) {
    unsigned count=0;
    unsigned first[]={0,1,2,3,4,16,257,4096};
    for (unsigned i=0;i<sizeof first/sizeof first[0];i++)
        for (int path=0;path<=3;path++) for (int oom=0;oom<2;oom++) {
            lifetime(first[i],path,oom);
            count++;
        }
    for (int m4=0;m4<2;m4++) {
        begin_case();
        spy.accept=m4;
        issue(&qa,"RB",257);
        mad_queue_flush(&qa);
        assert(!spy.released);
        ordinary(&qb);
        assert(!spy.released);
        ordinary(&qb);
        assert(spy.released==257 && spy.unres==129);
        end_case();
    }
    begin_case();
    assert(mad_mtl4_open_mtl3_cb(&qa));
    mad_mtl4_defer_free(&dev,RESOURCE+(++spy.issued),1);
    for (int k=0;k<16;k++) ordinary(&qb);
    assert(!spy.released);
    assert(!mad_m4_publish(&qb,&qa.m4_open_batch,qa.open_cb,100));
    assert(!mad_m4_publish(&qa,&qa.m4_open_batch,qa.open_cb+1,100));
    assert(!mad_m4_publish(&qa,&qa.m4_open_batch,qa.open_cb,0));
    mad_queue_flush(&qa);
    ordinary(&qb);
    assert(!spy.released);
    ordinary(&qb);
    assert(spy.released==1);
    end_case();
    begin_case();
    spy.accept=1; spy.no_feedback=1;
    for (int i=0;i<MAD_M4_MAX_FEEDBACK+5;i++) {
        issue(&qa,"R",1);
        mad_queue_flush(&qa);
    }
    assert(spy.m4==MAD_M4_MAX_FEEDBACK && spy.committed==5 && !spy.released);
    spy.no_feedback=0;
    for (int i=0;i<4;i++) mad_m4_collect(&dev,0);
    assert(!dev.m4life->receipts && spy.released==spy.issued-2);
    end_case();
    for (int m4=0;m4<2;m4++) {
        begin_case();
        spy.accept=m4; spy.no_feedback=spy.no_status=1;
        issue(&qa,"R",257);
        mad_queue_flush(&qa);
        assert(!mad_m4_drain(&dev,3) && dev.device_lost && !spy.released && spy.clock_ms==3);
        if (!m4) cb[qa.pending[0]].status=WMTCommandBufferStatusError;
        spy.feedback_error=qa.last_serial; spy.no_feedback=0;
        end_case();
    }
    printf("PASS lifetime matrix=%u grace=2 cross_owner=3 missing_receipt=1 teardown=2\n",count);
}
static void guard_cases(void) {
    for (int path=0;path<3;path++) {
        begin_case();
        spy.accept=1; spy.split=path!=0; spy.force_full=path==2;
        assert(mad_mtl4_open_mtl3_cb(&qb));
        UINT64 serial=dev.gpu_serial;
        issue(&qa,"B",1);
        assert(qa.open_cb && !spy.m4 && dev.mtl4_m3_open==2 && (UINT64)dev.gpu_serial==serial);
        assert(spy.cancel==(path==1));
        mad_queue_flush(&qa); mad_queue_flush(&qb);
        issue(&qa,"B",1);
        assert(!qa.open_cb && spy.m4==1 && !dev.mtl4_m3_open);
        mad_mtl4_sync_publish_mtl3_atomic(&dev,7);
        mad_mtl4_sync_publish_mtl3_locked(&dev,6);
        assert(dev.mtl3_waited_mtl4==7);
        end_case();
    }
    begin_case();
    spy.split=spy.interleave=spy.accept=1;
    issue(&qa,"B",1);
    assert(qa.open_cb && !spy.m4 && spy.cancel==1 && spy.tokens==1 && dev.gpu_serial==100);
    dev.mtl4_m3_open--;
    mad_queue_flush(&qa);
    end_case();
    begin_case();
    spy.split=spy.fail_commit=spy.accept=1;
    issue(&qa,"CB",1); mad_queue_flush(&qa);
    assert(spy.cancel==1 && !spy.m4 && !strcmp(spy.submitted,"CB"));
    end_case();
    puts("PASS guard paths=3 during_prepare=1 rejected_commit=1");
}
int main(void) {
    replay_cases();
    lifetime_cases();
    guard_cases();
    return 0;
}
