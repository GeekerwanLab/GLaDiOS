// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Run the extracted record-ahead queue against real Metal. Use synthetic
// descriptors, simulated task samples and the Windows stubs in Pipeline.c.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <assert.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <stdatomic.h>
#include <unistd.h>

static _Atomic unsigned footprint = 9920;
static _Atomic uint32_t g_ext_pressure_tier;
static int adaptive;
static int wmtr_enabled(void) { return 0; }
static void deck_ext_pressure_install_observer(void) {}
static uint64_t madeira_ram_cap(void) { return 10240ull << 20; }
static int madeira_cfg_int(const char *key, int fallback) {
    return !strcmp(key,"pso-archive-adaptive") ? adaptive : fallback;
}
static kern_return_t sample(task_name_t task, task_flavor_t flavor, task_info_t data,
                            mach_msg_type_number_t *count) {
    assert(task == mach_task_self() && flavor == TASK_VM_INFO && *count >= TASK_VM_INFO_REV4_COUNT);
    task_vm_info_data_t *info = (task_vm_info_data_t *)data;
    info->phys_footprint = (uint64_t)atomic_load(&footprint) << 20;
    info->limit_bytes_remaining = (12288ull << 20) - info->phys_footprint;
    *count = TASK_VM_INFO_REV4_COUNT;
    return KERN_SUCCESS;
}
#define task_info sample
#include "DeckPipelineArchive.h"
#undef task_info
#include "DeckPipelineHost.h"

static struct deck_pipeline_archive cache;
static id<MTLDevice> gpu;
static uintptr_t compile_render(uintptr_t pointer) {
    @autoreleasepool {
        NSError *error = nil;
        id<MTLRenderPipelineState> state = deck_arch_new_render_pso(
            &cache, gpu, (MTLRenderPipelineDescriptor *)pointer, MTLPipelineOptionNone, 0, &error);
        assert(state && !error);
        return (uintptr_t)state;
    }
}
#define mad_new_render_pipeline(device,desc,vd,err,name) compile_render(*(desc))
#define DECK_PSO_FIXTURE
#define DECK_REAL_METAL
#include "../Runtime/Pipeline.c"

static MTLRenderPipelineDescriptor *descriptor(id<MTLLibrary> lib, uint32_t tag) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
    MTLFunctionConstantValues *v = [MTLFunctionConstantValues new];
    [v setConstantValue:&tag type:MTLDataTypeUInt atIndex:0];
    NSError *error = nil;
    id<MTLFunction> vs = [lib newFunctionWithName:@"vs"];
    id<MTLFunction> fs = [lib newFunctionWithName:@"fs" constantValues:v error:&error];
    assert(vs && fs && !error);
    deck_arch_tag_function(vs,lib,@"vs",nil);
    deck_arch_tag_function(fs,lib,@"fs",v);
    d.vertexFunction = vs;
    d.fragmentFunction = fs;
    [vs release];
    [fs release];
    [v release];
    return d;
}

static void draw(id<MTLCommandQueue> q, id<MTLTexture> target, uintptr_t pipeline, uint32_t tag) {
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
    [enc setRenderPipelineState:(id<MTLRenderPipelineState>)pipeline];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    assert(cb.status == MTLCommandBufferStatusCompleted);
    uint8_t rgba[4] = {0};
    [target getBytes:rgba bytesPerRow:4 fromRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0];
    assert(rgba[0] == (tag & 255) && rgba[1] == ((tag >> 8) & 255) && rgba[3] == 255);
}

static void wait_until(uint64_t ns) {
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    for (;;) {
        uint64_t now = deck_arch_now_ns();
        if (now >= ns) return;
        /* Limit timer coalescing without spinning on a core. */
        uint64_t delta = ns-now;
        if (delta > 250000) delta /= 2;
        mach_wait_until(mach_absolute_time() + delta*tb.denom/tb.numer);
    }
}

/* Bind eight cold PSOs, draw with the last one, then issue another
 * independent draw. Keep every descriptor alive until both draws finish
 * so a slow worker cannot hide in teardown between the two measurements. */
static uint64_t draw_pair(id<MTLLibrary> lib, id<MTLCommandQueue> q, id<MTLTexture> target,
                          unsigned seed, unsigned index) {
    struct mad_pso p[9];
    for (unsigned j=0; j<9; ++j) {
        ready(&p[j],0);
        p[j].extra.rp = (uintptr_t)descriptor(lib,seed+j);
    }
    uint64_t start = deck_arch_now_ns();
    for (unsigned j=7; j<=8; ++j) {
        struct mad_list list = {0};
        ID3D12CommandList *recorded = &list;
        uint64_t bind = deck_arch_now_ns();
        for (unsigned k=j==7 ? 0 : 8; k<=j; ++k) list_SetPipelineState(&list,&p[k]);
        mad_list_push(&list,MC_DRAW);
        list.closed=1;
        mad_prebuild_lists(1,&recorded);
        uintptr_t state = mad_pso_realize(&p[j]);
        uint64_t wait = deck_arch_now_ns()-bind;
        assert(state);
        draw(q,target,state,seed+j);
        printf("FIRST %u 0 %llu %llu\n",index+j-7,wait,wait);
    }
    for (unsigned j=0; j<9; ++j) {
        drained(&p[j]);
        assert(!pthread_mutex_destroy(&p[j].rlock));
        [(id)p[j].rps release];
        [(id)p[j].extra.rp release];
    }
    return deck_arch_now_ns()-start;
}

/* One process per variant. A nonzero cadence supplies an identical period
 * between arrivals in both arms. Cold comparisons must use disjoint tags.
 * The read-only child repeats its own parent's exact tag range. */
static void first_use(const char *dir, unsigned flags, unsigned seed, unsigned count,
                      unsigned lead_us, unsigned period_us, int readonly, int transient) {
    option = 1;
    selective = flags & 1;
    adaptive = !!(flags & 2);
    int burst = !!(flags & 8);
    if (burst) {
        assert(!lead_us && !readonly && !transient && !(count % 2));
        footprint = 10800;
        assert(!deck_pso_sample().prepare);
    }
    setenv("MADEIRA_ARCH_CHUNK",readonly ? "0" : "128",1);
    setenv("MADEIRA_PSO_ARCHIVE_MTL4","1",1);
    gpu = MTLCreateSystemDefaultDevice();
    assert(gpu);
    NSError *error = nil;
    id<MTLLibrary> lib = [gpu newLibraryWithSource:
        @"#include <metal_stdlib>\nusing namespace metal;\n"
         "constant uint tag [[function_constant(0)]];\n"
         "vertex float4 vs(uint i [[vertex_id]]) {\n"
         "  return float4(float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1), 0, 1); }\n"
         "fragment float4 fs(float4 p [[position]]) {\n"
         "  return float4(float(tag & 255u)/255, float((tag>>8)&255u)/255,\n"
         "                sin(p.x + float(tag >> 16)), 1); }\n" options:nil error:&error];
    assert(lib && !error);
    id<MTLCommandQueue> q = [gpu newCommandQueue];
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
        MTLPixelFormatRGBA8Unorm width:8 height:8 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    t.storageMode = MTLStorageModeShared;
    id<MTLTexture> target = [gpu newTextureWithDescriptor:t];
    assert(q && target);
    deck_arch_init(&cache);
    if (flags & 4) {
        setenv("MADEIRA_PSO_ARCHIVE_DIR",dir,1);
        assert(deck_arch_auto_init_dxmt(&cache,"dxmt"));
    } else {
        assert(deck_arch_set_dir(&cache,dir));
    }
    deck_arch_ensure_loaded(&cache,gpu);
    if (flags & 4) {
        assert(!deck_arch_set_dir(&cache,dir));
        assert(atomic_load(&cache.dir_source)==1);
    }
    int m4 = atomic_load(&cache.mode)==4;
    if (m4) assert(cache.m4_adaptive == adaptive);
    struct deck_arch_m4_comp_slot *held_slot = NULL;
    uint64_t pair_total = 0;
    for (unsigned i=0; i<count; i+=burst ? 2 : 1) @autoreleasepool {
        if (burst) {
            pair_total += draw_pair(lib,q,target,seed+9*(i/2),i);
            continue;
        }
        if (transient) {
            footprint = (i>=16 && i<32) ? 10600 : 8600;
            if (i==32) {
                deck_arch_flush(&cache,1);
                if (m4) assert(!cache.m4_cap_slot && cache.m4_comp_slot);
                usleep(1100000);
#if DECK_ARCH_HAS_MTL4_SDK
                if (m4 && adaptive && !readonly && !atomic_load(&cache.disk_cap_reached)) {
                    assert(atomic_load(&cache.m4_retry_ns));
                    assert(deck_capture_budget(&cache).resume);
                    /* A warning arrives after several misses race to enqueue
                     * recovery but before the serial worker samples the task. */
                    dispatch_queue_t flush = (dispatch_queue_t)DECK_ARCH_LOAD_ID(cache.m4_flush_q_ref);
                    dispatch_suspend(flush);
                    dispatch_apply(16,dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^(size_t unused) {
                        deck_capture_retry(&cache);
                    });
                    assert(atomic_load(&cache.m4_retry_ns)==UINT64_MAX);
                    g_ext_pressure_tier = 2;
                    assert(!deck_capture_budget(&cache).resume && !deck_pso_sample().prepare);
                    dispatch_resume(flush);
                    deck_arch_flush(&cache,1);
                    uint64_t when = atomic_load(&cache.m4_retry_ns);
                    assert(when && when!=UINT64_MAX && !cache.m4_cap_slot && cache.m4_comp_slot);
                    g_ext_pressure_tier = 0;
                    wait_until(when);
                    assert(deck_capture_budget(&cache).resume);
                    /* Keep one reference across the swap to exercise the drain. */
                    held_slot = deck_arch_m4_acquire_comp_slot(&cache);
                    assert(held_slot && !held_slot->is_capturing);
                }
#endif
            }
        }
        uint32_t tag = seed+i;
        MTLRenderPipelineDescriptor *d = descriptor(lib,tag);
        struct mad_pso p;
        ready(&p,0);
        p.born_present = 2000+i;
        p.extra.rp = (uintptr_t)d;
        struct mad_list list = {0};
        uint64_t created = deck_arch_now_ns();
        deck_first_use_created(&p);
        uint64_t returned = deck_arch_now_ns();
        wait_until(created+(uint64_t)lead_us*1000);
        uint64_t bind = deck_arch_now_ns();
        list_SetPipelineState(&list,&p);
        mad_list_push(&list,MC_DRAW);
        list.closed=1;
        ID3D12CommandList *recorded = &list;
        mad_prebuild_lists(1,&recorded);
        uintptr_t state = mad_pso_realize(&p);
        uint64_t done = deck_arch_now_ns();
        assert(state);
        draw(q,target,state,tag);
        printf("FIRST %u %llu %llu %llu\n",i,returned-created,done-bind,done-created);
        drained(&p);
#if DECK_ARCH_HAS_MTL4_SDK
        if (held_slot) {
            uint64_t retry = atomic_load(&cache.m4_retry_ns);
            assert(retry==0 || retry==UINT64_MAX); /* post_miss already scheduled it */
            deck_arch_m4_comp_slot_release(held_slot);
            held_slot = NULL;
            deck_arch_flush(&cache,1);
            assert(cache.m4_cap_slot && !cache.m4_comp_slot && !atomic_load(&cache.m4_retry_ns));
        }
#endif
        assert(!pthread_mutex_destroy(&p.rlock));
        [(id)state release];
        [d release];
        wait_until(created+(uint64_t)period_us*1000);
    }
    deck_arch_flush(&cache,1);
    struct deck_archive_stats stats;
    deck_arch_get_stats(&cache,&stats);
    assert(!g_pa_skips && !g_pa_failed && !deck_select.reserved);
    if (m4 && (readonly || atomic_load(&cache.disk_cap_reached)))
        assert(!cache.m4_cap_slot);
    printf("RESULT mode=%llu hits=%llu misses=%llu chunks=%llu bytes=%llu queued=%u ready=%u late=%u "
           "pressure=%u gpu=%u waits=%llu replaced=%ld pair_ns=%llu\n",stats.mode,stats.hits,stats.misses,stats.chunks,
           stats.disk_bytes,deck_select.queued,deck_select.ready,deck_select.late,deck_select.pressure,
           count,atomic_load(&cache.m4_backpressure_waits),(long)deck_replaced,pair_total);
    deck_arch_destroy(&cache,0);
    [q release];
    [target release];
    [lib release];
    [gpu release];
}

#ifndef DECK_IOS_FIXTURE
int main(int argc, char **argv) {
    assert(argc==9);
    @autoreleasepool {
        first_use(argv[1],atoi(argv[2]),(unsigned)strtoul(argv[3],NULL,10),atoi(argv[4]),
                  atoi(argv[5]),atoi(argv[6]),atoi(argv[7]),atoi(argv[8]));
    }
}
#endif
