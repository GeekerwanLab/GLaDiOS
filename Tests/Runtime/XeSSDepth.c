// SPDX-License-Identifier: GPL-3.0-only
// No game, GPU or shader. The host supplies COM, lock and Metal stubs.
// The command data, frame recorder, descriptor and replay validation
// all come from the restored renderer under test.
#include <assert.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "madeira_ir_abi.h"

typedef int INT, HRESULT, SRWLOCK, IID, D3D12_COMMAND_LIST_TYPE, ID3D12GraphicsCommandList7Vtbl;
typedef int D3D12_VIEWPORT, D3D12_RECT, D3D12_PRIMITIVE_TOPOLOGY, DXGI_FORMAT;
typedef unsigned UINT;
typedef uint8_t UINT8;
typedef uint16_t UINT16;
typedef uint32_t UINT32;
typedef uint64_t UINT64, obj_handle_t;
typedef long LONG;
typedef int64_t LONG64;
enum WMTIndexType { Index16 };
enum { S_OK, E_INVALIDARG = -1, E_NOTIMPL = -2, E_OUTOFMEMORY = -3 };
enum { D3D12_COMMAND_LIST_TYPE_DIRECT, D3D12_COMMAND_LIST_TYPE_COMPUTE,
       D3D12_RESOURCE_DIMENSION_TEXTURE2D, DXGI_FORMAT_R16G16_FLOAT, DXGI_FORMAT_R32G32_FLOAT };
enum WMTPixelFormat { WMTPixelFormatBGRA8Unorm = 1, WMTPixelFormatRG11B10Float, WMTPixelFormatRGB10A2Unorm,
       WMTPixelFormatRGBA16Float, WMTPixelFormatRG16Float, WMTPixelFormatRG32Float,
       WMTPixelFormatDepth32Float, WMTPixelFormatDepth32Float_Stencil8, WMTPixelFormatDepth16Unorm,
       WMTPixelFormatR32Float, WMTPixelFormatR16Float, WMTPixelFormatR8Unorm, WMTPixelFormatRG16Unorm,
       WMTPixelFormatRGBA16Unorm, WMTPixelFormatX32_Stencil8, WMTPixelFormatRGBA8Unorm };
#define D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS 1
#define D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET 2
#define WINAPI
#define __declspec(x)
#define FAILED(hr) ((hr) < 0)
#define SRWLOCK_INIT 0
#define InterlockedIncrement64(p) (++*(p))
#define InterlockedIncrement(p) (++*(p))
#define InterlockedDecrement(p) (--*(p))
#define InterlockedExchangeAdd(p,n) (*(p) += (n))
#define AcquireSRWLockShared(p) assert((* (p))++ == 0)
#define ReleaseSRWLockShared(p) assert((* (p))-- == 1)
#define AcquireSRWLockExclusive AcquireSRWLockShared
#define ReleaseSRWLockExclusive ReleaseSRWLockShared
#define EnterCriticalSection AcquireSRWLockShared
#define LeaveCriticalSection ReleaseSRWLockShared
#define ID3D12CommandAllocator_AddRef(p) abort()
#define ID3D12CommandAllocator_Release(p) abort()
#define NSObject_release(p) ((void)(p))
static LONG InterlockedCompareExchange(LONG *p, LONG next, LONG expected) {
    LONG old = *p;
    if (old == expected) *p = next;
    return old;
}
struct WMTFXTemporalScalerInfo {
    UINT color_format, output_format, depth_format, motion_format;
    UINT input_width, input_height, output_width, output_height;
    float input_content_min_scale, input_content_max_scale;
    bool auto_exposure, input_content_properties_enabled, requires_synchronous_initialization;
};
struct WMTFXTemporalScalerProps {
    UINT input_content_width, input_content_height;
    bool reset, depth_reversed;
    float motion_vector_scale_x, motion_vector_scale_y, jitter_offset_x, jitter_offset_y, pre_exposure;
};
#include "fx_pre.h"
#include "depth_pair.h"

static int g_list_vtbl, g_device_vtbl, g_res_vtbl;
struct mad_device {
    int *vtbl, list_lock, view_lock;
    UINT nsrv, nuav;
    struct mad_resource *srv_res[8], *uav_res[4];
    struct bcd_fx_cache bcd_fx;
    LONG64 xess_gpu_frame;
    LONG xess_recorded;
    UINT fx_providers;
    int xess_on, f5_nonrender;
    obj_handle_t mtl_device;
};
struct mad_queue {
    struct mad_device *device;
    UINT type, f6_npend, submit_lock;
    struct ideck_xess_pair xess;
    struct ideck_xess_stats xess_stats;
};
typedef struct mad_resource {
    int *vtbl, is_depth;
    LONG refs;
    struct mad_device *owner;
    UINT width, height, tex_pf, nxview, serial;
    UINT64 texture, bcd_fx_2d, gpu_resource_id;
    struct { UINT lvl0, sl0, nsl, pf; UINT64 id; } xview[1];
    struct { UINT Dimension, DepthOrArraySize, Flags, Format; struct { UINT Count; } SampleDesc; } desc;
} ID3D12Resource;
static void ID3D12Resource_Release(ID3D12Resource *r) {
    assert(!r->owner->view_lock && !r->owner->list_lock && !r->owner->bcd_fx.lock);
    assert(r->refs > 0);
    --r->refs;
}
struct mad_list;
#include "depth_recording.h"

struct mad_alloc { LONG generation; };
struct mad_pso { int is_compute; char vs_name[64], ps_name[64]; UINT tg[3]; struct ideck_xess_layout xess_layout; };
struct mad_heap { struct mad_device *owner; struct mad_descriptor *cpu; UINT64 gpu_address; UINT count; };
struct mad_rootsig {
    struct madeira_ir_root_param params[MAD_ROOT_PARAM_MAX];
    struct madeira_ir_root_range *ranges;
    UINT nparams, nranges;
};
static const char *route = "xess";
struct mad_exec {
    struct mad_queue *q;
    struct mad_pso *cpso;
    struct mad_rootsig *rs, *crs;
    struct mad_heap *srv;
    struct mad_resource *depth, *rt[8];
    UINT nrt; bool reset;
    UINT64 root[MAD_ROOT_PARAM_MAX], croot[MAD_ROOT_PARAM_MAX];
    UINT cur, skipped, frames;
    int npend, mode, fence_needed, f6_sync_needed, f6_list_start, f6_enc_synced;
    int f7_all, f7_reason, f7_open, f7_mask;
    obj_handle_t cb;
};
#define MAD_SKIP(e) ((e)->skipped++)
#define InterlockedExchange(p,v) (*(p)=(v))
#define exec_flush_clear(e,i) abort()
#define exec_end(e) ((void)(e))
#define mad_enc_fence_obj(d) 0
#define MTLCommandBuffer_blitCommandEncoder(cb) 0
#define f6_drain(...) abort()
#define f6_encode(...) abort()
#define MTLCommandEncoder_endEncoding(sync) abort()
#define MTLDevice_supportsFXTemporalScaler(d) 1
#define mad_resolve_view(r,pf,lvl,sl) ((r)->texture)
static int scaler_ready=1;
static obj_handle_t MTLDevice_newTemporalScaler(obj_handle_t d, const struct WMTFXTemporalScalerInfo *p) {
    const struct bcd_wmt_info *info=(const void *)p;
    assert(p->depth_format==WMTPixelFormatDepth32Float_Stencil8 && p->output_width==1158);
    assert(p->output_height==756 && p->input_width==(BCD_FX_TAG|579) && p->input_height==378);
    assert(info->output_motion && info->mask_format==WMTPixelFormatR8Unorm);
    return scaler_ready;
}
static void MTLCommandBuffer_encodeTemporalScale(obj_handle_t cb, obj_handle_t scaler,
    obj_handle_t color, obj_handle_t output, obj_handle_t depth, obj_handle_t motion, obj_handle_t exposure,
    obj_handle_t fence, const struct WMTFXTemporalScalerProps *p) {
    struct mad_exec *e=(void *)(uintptr_t)cb;
    const struct bcd_wmt_props *props=(const void *)p;
    assert(scaler && color==10 && output==11 && depth==13 && motion==127 && !exposure);
    assert(props->mask==16 && p->depth_reversed && p->input_content_width==(BCD_FX_TAG|579));
    assert(p->input_content_height==378 && e->q->device->bcd_fx.lock);
    if (e->q->xess.motion) {
        assert(e->q->xess.depth->refs>=2 && e->q->xess.motion->refs>=2);
    }
    e->reset=p->reset;
    ++e->frames;
}
static void ideck_xess_drop(struct mad_queue *q);
static void ideck_xess_encode(struct mad_exec *e, const struct bcd_fx_frame *p);
static int mad_cfg_str_pe(const char *key, char *s, size_t n) {
    assert(!strcmp(key,"bcd-fx-backend") || !strcmp(key,"bcd-fx-plan"));
    snprintf(s,n,"%s",!strcmp(key,"bcd-fx-backend") ? route : "579,378,1158,756,2316,1512");
    return 1;
}
static unsigned execute_reports, present_reports, xess_reports, ngx_reports;
static void d3d12_log(const char *fmt, ...) {
    if (strstr(fmt,"[fx-provider]")) {
        va_list args;
        va_start(args,fmt);
        const char *source=va_arg(args,const char *);
        LONG frame=va_arg(args,LONG);
        UINT history=va_arg(args,UINT);
        va_end(args);
        if (!strcmp(source,"xess")) { ++xess_reports; assert(frame==1 && history==0x80000001u); }
        else { ++ngx_reports; assert(!strcmp(source,"ngx") && frame==6003 && history==1); }
        return;
    }
    if (!strstr(fmt,"[fx-xess-stats]")) return;
    char line[512];
    va_list args;
    va_start(args,fmt);
    vsnprintf(line,sizeof line,fmt,args);
    va_end(args);
    assert(strstr(line," encoded=") && strstr(line," presentDrop="));
    assert(strstr(line," ignored1x1=") && strstr(line," only1x1=") && strstr(line," multiVelocity="));
    if (strstr(line,"] execute ")) ++execute_reports;
    else if (strstr(line,"] present ")) ++present_reports;
    else abort();
}
#include "fx_encode.h"
#include "fx_record.h"
struct mad_swapchain { struct mad_device *dev; struct mad_queue *queue; };
static void present(struct mad_swapchain *s) {
#include "depth_present.h"
}

static struct mad_device dev = {.vtbl=&g_device_vtbl};
static struct mad_resource texture(UINT id, UINT w, UINT h, UINT pf) {
    return (struct mad_resource){.vtbl=&g_res_vtbl, .owner=&dev, .refs=1, .texture=id,
        .gpu_resource_id=id, .width=w, .height=h, .tex_pf=pf,
        .desc={.Dimension=D3D12_RESOURCE_DIMENSION_TEXTURE2D,.DepthOrArraySize=1,.SampleDesc.Count=1}};
}
static struct mad_list new_list(void) {
    return (struct mad_list){.vtbl=&g_list_vtbl,.type=D3D12_COMMAND_LIST_TYPE_DIRECT,.device=&dev};
}
static void reject(struct bcd_fx_request r, struct mad_resource *depth) {
    struct mad_list *l=(void *)(uintptr_t)r.list;
    unsigned before=l->ncmds;
    LONG refs=depth->refs;
    assert(MadeiraD3D12MetalFXV1(&r)==E_INVALIDARG);
    assert(l->ncmds==before && depth->refs==refs);
}
static void release_storage(struct mad_list *l) {
#ifdef IDECK_COMMANDS_H
    ideck_cmd_destroy(&l->extra);
#endif
    free(l->cmds); free(l->used); free(l->cdata);
}
int main(void) {
    struct mad_resource color=texture(10,579,378,WMTPixelFormatRGBA16Float);
    struct mad_resource output=texture(11,1158,756,WMTPixelFormatRGBA16Float);
    struct mad_resource motion=texture(127,1158,756,WMTPixelFormatRG16Float);
    struct mad_resource depth=texture(13,580,380,WMTPixelFormatDepth32Float_Stencil8);
    struct mad_resource velocity=texture(14,580,380,WMTPixelFormatRGBA16Unorm);
    struct mad_resource alternate=texture(15,580,380,WMTPixelFormatDepth16Unorm);
    struct mad_resource mask=texture(16,579,378,WMTPixelFormatR8Unorm);
    struct mad_resource constant=texture(18,1,1,WMTPixelFormatRGBA8Unorm);
    struct mad_resource second=texture(19,1,1,WMTPixelFormatRGBA8Unorm);
    struct mad_resource another=texture(20,580,380,WMTPixelFormatRG16Unorm);
    struct mad_resource other=texture(17,1158,756,WMTPixelFormatRG16Float);
    other.desc.Flags=D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    depth.is_depth=alternate.is_depth=1;
    depth.nxview=1; depth.xview[0].nsl=1; depth.xview[0].pf=depth.tex_pf; depth.xview[0].id=113;
    output.desc.Flags=motion.desc.Flags=D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    dev.srv_res[0]=&depth; dev.srv_res[1]=&velocity; dev.srv_res[2]=&alternate; dev.nsrv=3;
    dev.uav_res[0]=&motion; dev.uav_res[1]=&other; dev.nuav=2; motion.serial=3405;
    struct mad_descriptor slots[8] = {0};
    struct mad_heap heap={&dev,slots,0x1000,8};
    struct madeira_ir_root_range ranges[] = {
        {.range_type=MADEIRA_IR_RANGE_SRV,.num_descriptors=3,.table_offset=1},
        {.range_type=MADEIRA_IR_RANGE_UAV,.num_descriptors=1,.table_offset=~0u}};
    struct mad_rootsig rs={.params={[2]={.type=MADEIRA_IR_PARAM_TABLE,.num_ranges=2}},.nparams=3,.nranges=2,.ranges=ranges};
    struct mad_pso pso={.is_compute=1,.vs_name="MainCS",.tg={8,8,1}};
    struct mad_queue q={.device=&dev}, unrelated={.device=&dev};
    struct mad_exec producer={.q=&q,.srv=&heap,.cpso=&pso,.crs=&rs,.cur=35};
    struct mad_exec consumer={.q=&q,.cur=2}, foreign={.q=&unrelated};
    producer.croot[2]=heap.gpu_address+sizeof(slots[0]);
    struct mad_cmd dispatch={.kind=MC_DISPATCH,.u.dispatch={.x=145,.y=95,.z=1}};
    struct mad_list list=new_list();
    struct bcd_fx_request r={.size=sizeof r,.op=BCD_FX_FRAME,.history=1,.flags=0x49,
        .device=(uintptr_t)&dev,.list=(uintptr_t)&list,.motion=(uintptr_t)&motion,.mask=(uintptr_t)&mask,
        .color=(uintptr_t)&color,.output=(uintptr_t)&output,.iw=579,.ih=378,.ow=1158,.oh=756,
        .scale_x=1,.scale_y=1,.pre_exposure=1};
    consumer.cb=(uintptr_t)&consumer; foreign.cb=(uintptr_t)&foreign;
    struct bcd_fx_request query={.size=sizeof query,.op=BCD_FX_QUERY,.device=(uintptr_t)&dev};
    struct bcd_fx_request xe_query=query;
    xe_query.history=0x80000000u;
    route="ngx";
    assert(MadeiraD3D12MetalFXV1(&query)==S_OK && !dev.xess_on);
    assert(MadeiraD3D12MetalFXV1(&xe_query)==E_NOTIMPL && !dev.xess_on);
    reject(r,&depth);
    dev.bcd_fx=(struct bcd_fx_cache){0}; route="xess";
    assert(MadeiraD3D12MetalFXV1(&query)==E_NOTIMPL && !dev.xess_on);
    assert(MadeiraD3D12MetalFXV1(&xe_query)==S_OK && dev.xess_on);
    dev.bcd_fx=(struct bcd_fx_cache){0}; dev.xess_on=0; route="dual";
    assert(MadeiraD3D12MetalFXV1(&query)==S_OK && !dev.xess_on);
    r.history=0x80000001u; reject(r,&depth); // NGX alone cannot activate deferred depth.
    assert(MadeiraD3D12MetalFXV1(&xe_query)==S_OK && dev.xess_on);
    assert(MadeiraD3D12MetalFXV1(&query)==S_OK && dev.xess_on && query.ow==xe_query.ow);
    r.history=1; reject(r,&depth); // A later NGX frame still requires explicit depth.
    r.history=0x80000001u;
    assert(!xess_reports && !ngx_reports);
    r.motion=0; reject(r,&depth); r.motion=(uintptr_t)&motion;
    r.flags=0; reject(r,&depth); r.flags=10; reject(r,&depth); r.flags=0x49;
    motion.height--; reject(r,&depth); motion.height++;
    --r.ow; reject(r,&depth); ++r.ow;
    // A fresh consumer list is recorded before the volatile producer table is filled.
    mad_list_push(&list,MC_BARRIER);
    mad_list_push(&list,MC_BARRIER);
    assert(MadeiraD3D12MetalFXV1(&r)==S_OK && !r.depth && list.ncmds==3);
    struct mad_cmd *packet=&list.cmds[2];
    assert(packet->kind==MC_BCD_FX && depth.refs==1 && motion.refs==1);
    bcd_fx_encode(&consumer,packet);
    assert(consumer.skipped==1 && !consumer.frames && !xess_reports && !ngx_reports);
    ideck_xess_dispatched(&producer,&dispatch);
    assert(!q.xess.motion);
    slots[2].texture_view_id=113;
    slots[3].texture_view_id=14;
    slots[5].texture_view_id=127;
    dev.xess_gpu_frame=10713;
    ideck_xess_dispatched(&producer,&dispatch);
    assert(q.xess.motion==&motion && q.xess.depth==&depth && q.xess.view==127);
    assert(depth.refs==2 && motion.refs==2);
    bcd_fx_encode(&foreign,packet);
    assert(foreign.skipped==1 && !foreign.frames && q.xess.motion==&motion);
    slots[2].texture_view_id=15; // Changes after the dispatch cannot redirect already encoded work.
    bcd_fx_encode(&consumer,packet);
    assert(consumer.frames==1 && dev.bcd_fx.frame_count==1 && consumer.fence_needed);
    assert(depth.refs==1 && motion.refs==1 && !q.xess.motion);
    bcd_fx_encode(&consumer,packet);
    assert(consumer.frames==1 && consumer.skipped==2); // One-shot consumption.
    ideck_xess_dispatched(&producer,&dispatch);
    assert(q.xess.depth==&alternate && alternate.refs==2);
    ++dev.xess_gpu_frame;
    bcd_fx_encode(&consumer,packet);
    assert(consumer.frames==1 && consumer.skipped==3 && alternate.refs==1);
    slots[2].texture_view_id=113;
    slots[5].texture_view_id=17;
    ideck_xess_dispatched(&producer,&dispatch);
    assert(q.xess.motion==&other);
    bcd_fx_encode(&consumer,packet);
    assert(consumer.frames==1 && consumer.skipped==4 && other.refs==1);
    slots[5].texture_view_id=127;
#define NO_PRODUCER() do { ideck_xess_dispatched(&producer,&dispatch); assert(!q.xess.motion && !q.xess.depth); } while(0)
    dev.srv_res[3]=&constant; dev.srv_res[4]=&second; dev.srv_res[5]=&another; dev.nsrv=6;
    {
        /* Use a padded SRV table followed by APPEND for the UAV. The declared
         * inputs are not the first descriptors in the heap or based at t0. */
        uint32_t info[] = {24, 0,0,0,0,0,0, 3,24,
                           3,2,7,7,2,0, 3,2,8,8,2,0, 6,2,4,4,2,0};
        uint32_t features[2] = {0,0};
#define LAYOUT() ideck_xess_layout_read((const unsigned char *)info,sizeof info, \
                                         (const unsigned char *)features,sizeof features)
        struct ideck_xess_layout map=LAYOUT();
        assert(map.reads==384 && map.space==2 && map.write==4);
        for (size_t n=0; n<sizeof info; ++n)
            assert(!ideck_xess_layout_read((const unsigned char *)info,n,
                                           (const unsigned char *)features,sizeof features).reads);
        features[0]=1u<<25; assert(!LAYOUT().reads); features[0]=0;
        info[0]=~0u; assert(!LAYOUT().reads); info[0]=24;
        info[7]=~0u; assert(!LAYOUT().reads); info[7]=3;
        info[8]=20; assert(!LAYOUT().reads); info[8]=24;
        info[9]=10; assert(!LAYOUT().reads); info[9]=3;
        info[16]=7; assert(!LAYOUT().reads); info[16]=2;
        info[17]=7; assert(!LAYOUT().reads); info[17]=8;
        info[18]=~0u; assert(!LAYOUT().reads);
        info[18]=7; assert(!LAYOUT().reads);
        info[18]=63; assert(LAYOUT().reads==UINT64_MAX-127);
        info[18]=8;
        info[21]=3; assert(!LAYOUT().reads); info[21]=6;
        info[24]=5; assert(!LAYOUT().reads); info[24]=4;
        const uint32_t compact[]={24,0,0,0,0,0,0,2,16,3,0,0,63,6,0,0,0};
        assert(ideck_xess_layout_read((const unsigned char *)compact,sizeof compact,
                                     (const unsigned char *)features,sizeof features).reads==UINT64_MAX);
        struct mad_queue local={.device=&dev};
        struct mad_exec ex=producer;
        struct mad_rootsig root=rs;
        struct madeira_ir_root_range rgs[]={ranges[0],ranges[1]};
        rgs[0].base_register=7; rgs[1].base_register=4;
        rgs[0].register_space=rgs[1].register_space=2;
        root.ranges=rgs;
        struct mad_pso shader=pso;
        ex.crs=&root; ex.cpso=&shader; ex.q=&local;
        slots[4].texture_view_id=15;
        ideck_xess_dispatched(&ex,&dispatch);
        assert(!local.xess.depth && local.xess_stats.ambiguous==1);
        shader.xess_layout=map;
        for (int trial=0; trial<6000; ++trial) {
            slots[4].texture_view_id=trial%2 ? 15 : 20;
            if (trial%3==0) { slots[2].texture_view_id=14; slots[3].texture_view_id=113; }
            else { slots[2].texture_view_id=113; slots[3].texture_view_id=14; }
            ideck_xess_dispatched(&ex,&dispatch);
            assert(local.xess.depth==&depth && local.xess.motion==&motion);
            assert(depth.refs==2 && motion.refs==2 && alternate.refs==1);
            ideck_xess_drop(&local);
        }
        assert(local.xess_stats.bound==6000 && local.xess_stats.filtered_slots==6000);
        assert(depth.refs==1 && motion.refs==1);
        shader.xess_layout.reads|=1ull<<9; /* A real second candidate is still ambiguous. */
        for (int i=0;i<2;i++) {
            slots[4].texture_view_id=i ? 15 : 20;
            ideck_xess_dispatched(&ex,&dispatch); assert(!local.xess.depth);
        }
        assert(local.xess_stats.ambiguous==3 && local.xess_stats.multiple_velocity==1);
        shader.xess_layout=map;
        rgs[1].register_space=9;
        ideck_xess_dispatched(&ex,&dispatch); assert(!local.xess.depth);
        rgs[1].register_space=2;
        rgs[0].base_register=8;
        ideck_xess_dispatched(&ex,&dispatch); assert(!local.xess.depth);
        rgs[0].base_register=7;
        root.params[1]=root.params[2];ex.croot[1]=ex.croot[2];
        ideck_xess_dispatched(&ex,&dispatch); assert(!local.xess.depth);
        ex.croot[1]=0;
        struct mad_heap truncated=heap; truncated.count=5; ex.srv=&truncated;
        ideck_xess_dispatched(&ex,&dispatch); assert(!local.xess.depth);
        ex.srv=&heap;
        /* Unused UAV slots still participate in invalidation of past producers. */
        slots[4].texture_view_id=0;
        ideck_xess_dispatched(&ex,&dispatch); assert(local.xess.depth==&depth);
        rgs[1].num_descriptors=2;
        slots[5].texture_view_id=17; slots[6].texture_view_id=127;
        ideck_xess_writes(&ex,&dispatch);
        assert(!local.xess.depth && !local.xess.motion && local.xess_stats.writes==1);
        slots[5].texture_view_id=127;slots[6].texture_view_id=0;
        assert(depth.refs==1 && motion.refs==1);
        /* A later pass reads a short tail of a 64-slot SRV table. Its
         * UAVs live in a separate table and must all remain checked. */
        {
            struct mad_exec later=ex;
            struct mad_rootsig rs2=root;
            struct mad_pso cs2=shader;
            struct madeira_ir_root_range spans[]={rgs[0],rgs[1]};
            struct mad_descriptor tail[72]={0};
            struct mad_heap last={&dev,tail,heap.gpu_address,72};
            later.crs=&rs2; later.cpso=&cs2; later.srv=&last;
            rs2.ranges=spans;
            rs2.params[1].num_ranges=rs2.params[2].num_ranges=1;
            rs2.params[1].first_range=0; rs2.params[2].first_range=1;
            spans[0].table_offset=0; spans[0].num_descriptors=64;
            spans[1].table_offset=0; spans[1].num_descriptors=2;
            later.croot[2]=last.gpu_address;
            tail[0].texture_view_id=17;
            cs2.xess_layout.reads=1ull<<7;
            const unsigned avail[]={39,63,13};
            for (unsigned k=0;k<3;k++) {
                unsigned first=last.count-avail[k];
                later.croot[1]=last.gpu_address+first*sizeof(tail[0]);
                tail[first].texture_view_id=14;
                ideck_xess_dispatched(&ex,&dispatch);
                assert(local.xess.depth==&depth && local.xess.motion==&motion);
                ideck_xess_writes(&later,&dispatch);
                assert(local.xess.depth==&depth && local.xess.motion==&motion);
                ideck_xess_drop(&local);
            }
            assert(local.xess_stats.checked_tails==3);
            tail[1].texture_view_id=127;
            ideck_xess_dispatched(&ex,&dispatch);
            ideck_xess_writes(&later,&dispatch);
            assert(!local.xess.depth && local.xess_stats.writes==2);
            tail[1].texture_view_id=0;
            unsigned unknown=local.xess_stats.unknown;
#define DROP_UNVERIFIED() do { ideck_xess_dispatched(&ex,&dispatch); \
    assert(local.xess.depth==&depth); ideck_xess_writes(&later,&dispatch); \
    ++unknown; assert(!local.xess.depth && local.xess_stats.unknown==unknown); } while(0)
            cs2.xess_layout.reads=0; DROP_UNVERIFIED();
            cs2.xess_layout.reads=1ull<<20; DROP_UNVERIFIED();
            cs2.xess_layout.reads=1ull<<7;
            later.croot[2]=last.gpu_address+(last.count-1)*sizeof(tail[0]);
            tail[last.count-1].texture_view_id=17;
            DROP_UNVERIFIED(); /* Truncated UAV array, even if u4 fits. */
            later.croot[2]=last.gpu_address;
            tail[0].texture_view_id=0; DROP_UNVERIFIED();
            assert(depth.refs==1 && motion.refs==1);
#undef DROP_UNVERIFIED
        }
        puts("PSV0: short read tables, 6000 padded tables, malformed declarations, true ambiguity and overwrite checks passed");
#undef LAYOUT
    }
    slots[4].texture_view_id=20; NO_PRODUCER(); // Two distinct, full-size velocity candidates.
    slots[4].texture_view_id=18; velocity.width--; NO_PRODUCER(); velocity.width++;
    slots[3].texture_view_id=19; NO_PRODUCER(); // Two constants, no valid velocity.
    assert(q.xess_stats.multiple_velocity==2 && !q.xess_stats.constant_only);
    slots[3].texture_view_id=14;
    slots[4].texture_view_id=15; NO_PRODUCER(); slots[4].texture_view_id=0;
    slots[3].texture_view_id=0; NO_PRODUCER(); slots[3].texture_view_id=14;
    slots[5].texture_view_id=0; NO_PRODUCER(); slots[5].texture_view_id=127;
    depth.xview[0].lvl0=1; NO_PRODUCER(); depth.xview[0].lvl0=0;
    depth.xview[0].pf=WMTPixelFormatX32_Stencil8; NO_PRODUCER(); depth.xview[0].pf=depth.tex_pf;
    depth.refs=0; NO_PRODUCER(); assert(motion.refs==1); depth.refs=1;
    motion.refs=0; NO_PRODUCER(); motion.refs=1;
    depth.is_depth=0; NO_PRODUCER(); depth.is_depth=1;
    velocity.width--; NO_PRODUCER(); velocity.width++;
    motion.height--; NO_PRODUCER(); motion.height++;
    pso.vs_name[0]='Z'; NO_PRODUCER(); pso.vs_name[0]='M';
    producer.croot[2]++; NO_PRODUCER(); producer.croot[2]--;
    ranges[0].num_descriptors=~0u; NO_PRODUCER(); ranges[0].num_descriptors=3;
    dispatch.u.dispatch.x++; NO_PRODUCER(); dispatch.u.dispatch.x--;
    pso.tg[0]=0; NO_PRODUCER(); pso.tg[0]=8;
    pso.tg[2]=2; NO_PRODUCER(); pso.tg[2]=1;
    slots[6].texture_view_id=17; ranges[1].num_descriptors=2; NO_PRODUCER();
    ranges[1].num_descriptors=1; slots[6].texture_view_id=0;
#undef NO_PRODUCER
    struct mad_cmd draw={.kind=MC_DRAW}, clear={.kind=MC_CLEAR_DS}, copy={.kind=MC_COPY_T2T};
    producer.rs=&rs; producer.root[2]=producer.croot[2];
    ideck_xess_dispatched(&producer,&dispatch);
    slots[5].texture_view_id=16;
    ideck_xess_writes(&producer,&draw);
    assert(q.xess.motion==&motion); // A mask write to another image is harmless.
    slots[5].texture_view_id=127;
    ideck_xess_writes(&producer,&draw);
    assert(!q.xess.motion && depth.refs==1);
    ideck_xess_dispatched(&producer,&dispatch);
    clear.u.clear.res=&depth;
    ideck_xess_writes(&producer,&clear);
    assert(!q.xess.motion && motion.refs==1);
    ideck_xess_dispatched(&producer,&dispatch);
    copy.u.tt.dst=&motion;
    ideck_xess_writes(&producer,&copy);
    assert(!q.xess.motion && depth.refs==1);
    ideck_xess_dispatched(&producer,&dispatch);
    struct mad_swapchain swap={.dev=&dev,.queue=&q};
    present(&swap);
    assert(!q.xess.motion && motion.refs==1 && depth.refs==1 && q.xess_stats.presented==1);
    ideck_xess_dispatched(&producer,&dispatch);
    producer.rt[0]=&motion; producer.nrt=1;
    slots[5].texture_view_id=16;
    ideck_xess_writes(&producer,&draw);
    assert(!q.xess.motion && q.xess_stats.writes==4);
    producer.nrt=0; slots[5].texture_view_id=127;

    motion.tex_pf=WMTPixelFormatRG32Float;
    velocity.width=velocity.height=1; velocity.tex_pf=WMTPixelFormatRGBA8Unorm;
    ideck_xess_dispatched(&producer,&dispatch);
    bcd_fx_encode(&consumer,packet);
    assert(consumer.frames==2 && depth.refs==1 && q.xess_stats.constant_only==1);
    dev.bcd_fx.scaler=0; scaler_ready=0;
    ideck_xess_dispatched(&producer,&dispatch);
    bcd_fx_encode(&consumer,packet);
    assert(consumer.frames==2 && consumer.skipped==5 && !q.xess.motion && depth.refs==1);
    assert(dev.bcd_fx.frame_count==2 && !dev.bcd_fx.lock);
    assert(q.xess_stats.absent==2 && q.xess_stats.expired==1 && q.xess_stats.wrong==1);
    assert(q.xess_stats.encode_failed==1 && q.xess_stats.encoded==2 && dev.xess_recorded==1);
    // Reproduce the two MainCS passes. The mask shader's table accumulates
    // unused SRVs, including a depth-like SRV, as the descriptor heap ages.
    scaler_ready=1;
    motion.tex_pf=WMTPixelFormatRG16Float;
    velocity.width=580; velocity.height=380; velocity.tex_pf=WMTPixelFormatRGBA16Unorm;
    struct mad_cmd mask_dispatch={.kind=MC_DISPATCH,.u.dispatch={.x=73,.y=48,.z=1}};
    struct mad_descriptor mask_slots[12]={0};
    struct mad_heap mask_heap={&dev,mask_slots,heap.gpu_address,12};
    struct madeira_ir_root_range mask_ranges[]={ranges[0],ranges[1]};
    mask_ranges[0].num_descriptors=7;
    struct mad_rootsig mask_rs=rs;
    mask_rs.ranges=mask_ranges;
    struct mad_exec mask_pass=producer;
    mask_pass.srv=&mask_heap; mask_pass.crs=&mask_rs;
    mask_slots[2].texture_view_id=113;
    mask_slots[3].texture_view_id=14;
    mask_slots[4].texture_view_id=15;
    for (unsigned j=5;j<9;j++) mask_slots[j].texture_view_id=200+j;
    mask_slots[9].texture_view_id=16;
    mask.desc.Flags=D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    dev.uav_res[2]=&mask; dev.nuav=3;
    // Padded 22-SRV producer. Reproduce 1155 formerly ambiguous tables in
    // 6000 executions. Alternate insertion order and include a second SRV
    // of the same velocity texture plus one at an unrelated resolution.
    struct mad_descriptor padded_slots[26]={0};
    struct mad_heap padded_heap={&dev,padded_slots,heap.gpu_address,26};
    producer.srv=&padded_heap;
    ranges[0].num_descriptors=22;
    padded_slots[2].texture_view_id=113;
    padded_slots[3].texture_view_id=14;
    velocity.nxview=1; velocity.xview[0].id=114; velocity.xview[0].pf=velocity.tex_pf; velocity.xview[0].nsl=1;
    padded_slots[4].texture_view_id=114;
    another.width=1158; another.height=756; padded_slots[5].texture_view_id=20;
    for (unsigned j=6;j<22;j++) padded_slots[j].texture_view_id=300+j;
    padded_slots[24].texture_view_id=127;
    UINT before=q.xess_stats.candidates;
    for (unsigned i=0;i<6000;i++) {
        dev.srv_res[0]=(i&1) ? &depth : &constant;
        dev.srv_res[3]=(i&1) ? &constant : &depth;
        padded_slots[22].texture_view_id=i<1155 ? 18 : 0;
        padded_slots[23].texture_view_id=i<1155 && (i&1) ? 19 : 0;
        ideck_xess_dispatched(&producer,&dispatch);
        assert(q.xess.motion==&motion && q.xess.depth==&depth);
        ideck_xess_writes(&mask_pass,&mask_dispatch);
        ideck_xess_dispatched(&mask_pass,&mask_dispatch);
        assert(q.xess_stats.candidates==before+2*i+1); // 8x8 mask covers only the input.
        // Even a full-size 16x16 dispatch must not invalidate the producer
        // when it targets a different UAV and fails the motion contract.
        pso.tg[0]=pso.tg[1]=16;
        ideck_xess_writes(&mask_pass,&mask_dispatch);
        ideck_xess_dispatched(&mask_pass,&mask_dispatch);
        pso.tg[0]=pso.tg[1]=8;
        assert(q.xess.motion==&motion && q.xess.depth==&depth && motion.refs==2 && depth.refs==2);
        bcd_fx_encode(&consumer,packet);
        assert(consumer.reset==(i==0) && consumer.frames==i+3);
        assert(!q.xess.motion && depth.refs==1 && motion.refs==1);
        present(&swap);
    }
    assert(execute_reports==10 && present_reports==10);
    assert(q.xess_stats.ignored_constants==1155 && q.xess_stats.constant_only==2);
    assert(q.xess_stats.multiple_velocity==2 && constant.refs==1 && second.refs==1 && another.refs==1);
    assert(q.xess_stats.encoded==6002 && q.xess_stats.execute==6007 && q.xess_stats.no_motion>=6000);
    // The same session can switch to NGX with the same low history ID.
    // It must reset temporal history, consume no XeSS depth, and discard
    // any still-pending producer before a subsequent XeSS request.
    assert(xess_reports==1 && !ngx_reports && dev.fx_providers==2);
    dev.bcd_fx.scaler=0; r.depth=(uintptr_t)&depth; r.history=1;
    ideck_xess_dispatched(&producer,&dispatch);
    assert(q.xess.motion==&motion && q.xess.depth==&depth);
    scaler_ready=0; reject(r,&depth); scaler_ready=1;
    assert(MadeiraD3D12MetalFXV1(&r)==S_OK);
    bcd_fx_encode(&consumer,&list.cmds[list.ncmds-1]);
    assert(consumer.frames==6003 && dev.bcd_fx.frame_count==6003 && !q.xess.motion);
    assert(consumer.reset && dev.bcd_fx.history==1 && ngx_reports==1 && dev.fx_providers==3);
    assert(depth.refs==1 && motion.refs==1);
    bcd_fx_encode(&consumer,&list.cmds[list.ncmds-1]);
    assert(consumer.frames==6004 && !consumer.reset);
    r.history=0x80000001u;
    assert(MadeiraD3D12MetalFXV1(&r)==S_OK); // XeSS can supply its own explicit depth too.
    bcd_fx_encode(&consumer,&list.cmds[list.ncmds-1]);
    assert(consumer.frames==6005 && consumer.reset && dev.bcd_fx.history==r.history);
    assert(xess_reports==1 && ngx_reports==1 && dev.xess_recorded==1);
    release_storage(&list);
    puts("Dual NGX/XeSS history, provider markers, replay, explicit depth and 6000 consecutive two-pass frames (1155 with 1x1 padding) passed");
}
