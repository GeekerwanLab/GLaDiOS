// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/* Milestone 2 Metal 4 backend compatibility, performance & falsification suite:
 *   1. Capability flags & 2-way 2048-slot hcache high working-set test (1536 buffers)
 *   2. Object + Mesh shaders (direct & compute-populated indirect + obj_tg_mem_len=15360)
 *   3. macOS/iOS 27 MTLFXTemporalScaler V2 subrect offsets + V2->V1 zero-offset cache hygiene
 *   4. MTL4CounterHeap hardware GPU timestamps (write + resolve + post-resolve blit barrier)
 *   5. Direct WMT single-pass vs Legacy BB parity + Barrier Narrowing & Anti-Aliasing falsification
 *      (when compiled with -DDXMT_NATIVE=1 -DDECK_MTL4_ENABLE_WMT_TRANSLATOR=1 -I<winemetal>) */

#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(DECK_MTL4_ENABLE_WMT_TRANSLATOR)
#ifndef DXMT_NATIVE
#define DXMT_NATIVE 1
#endif
#include "winemetal.h"
#endif

#ifndef DECK_MTL4_ENABLE_METALFX
#define DECK_MTL4_ENABLE_METALFX 1
#endif

#import "DeckMetal4Backend.h"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#import "DeckPipelineArchive.h"
#pragma clang diagnostic pop

#if __has_feature(objc_arc)
#define COMPAT_RELEASE(x) ((void)(x))
#define COMPAT_HANDLE(x)  ((uint64_t)(uintptr_t)(__bridge void *)(x))
#define COMPAT_CF_BRIDGE(T, x) ((__bridge T)(x))
#else
#define COMPAT_RELEASE(x) do { if (x) { [(x) release]; (x) = nil; } } while (0)
#define COMPAT_HANDLE(x)  ((uint64_t)(uintptr_t)(x))
#define COMPAT_CF_BRIDGE(T, x) ((T)(x))
#endif

static int g_pass = 0;
static int g_fail = 0;

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "[FAIL] %s:%d: " fmt "\n", __func__, __LINE__, ##__VA_ARGS__); \
        g_fail++; \
        return 0; \
    } \
} while (0)

/* ---- Test 1: Caps & 2-Way 2048-Slot hcache (1536 distinct buffers) ------ */
static int test_caps_and_hcache_1536(id<MTLDevice> dev, DeckMTL4Queue *q) {
    printf("--- Test 1: Caps & 2-Way 2048-Slot hcache (1536 buffers) ---\n");
    DeckMTL4Caps caps;
    deck_mtl4_query_caps(dev, DECK_MTL4_MODE_ON, &caps);
    CHECK(caps.available == 1u && caps.enabled == 1u, "MTL4 caps unavailable");
    CHECK((caps.feature_flags & DECK_MTL4_FEAT_OBJECT_MESH) != 0u,
          "missing DECK_MTL4_FEAT_OBJECT_MESH (flags=0x%llx)", (unsigned long long)caps.feature_flags);
    CHECK((caps.feature_flags & DECK_MTL4_FEAT_COUNTER_HEAP_TS) != 0u,
          "missing DECK_MTL4_FEAT_COUNTER_HEAP_TS (flags=0x%llx)", (unsigned long long)caps.feature_flags);
    CHECK(sizeof(DeckMTL4Caps) == 48u, "DeckMTL4Caps size=%zu expected 48", sizeof(DeckMTL4Caps));
    uint64_t qfreq = deck_mtl4_queue_timestamp_frequency(q);
    CHECK(caps.timestamp_frequency_hz > 0u &&
          (uint64_t)caps.timestamp_frequency_hz == (qfreq <= UINT32_MAX ? qfreq : (uint64_t)UINT32_MAX),
          "caps.timestamp_frequency_hz=%u mismatch qfreq=%llu",
          caps.timestamp_frequency_hz, (unsigned long long)qfreq);
#if defined(__IPHONE_27_0) || defined(__MAC_27_0)
    if (@available(iOS 27.0, macOS 27.0, *)) {
        if ([MTLFXTemporalScalerDescriptor supportsDevice:dev] &&
            [MTLFXTemporalScalerDescriptor respondsToSelector:@selector(supportsMetal4FX:)] &&
            [MTLFXTemporalScalerDescriptor supportsMetal4FX:dev]) {
            CHECK((caps.feature_flags & DECK_MTL4_FEAT_FX_SUBRECT_OFFSETS) != 0u,
                  "missing DECK_MTL4_FEAT_FX_SUBRECT_OFFSETS on OS 27+ (flags=0x%llx)",
                  (unsigned long long)caps.feature_flags);
        }
    }
#endif

    NSString *src =
        @"#include <metal_stdlib>\n"
        @"using namespace metal;\n"
        @"kernel void read_one(device const uint *in0 [[buffer(0)]],\n"
        @"                     device uint *outBuf [[buffer(1)]],\n"
        @"                     constant uint &idx [[buffer(2)]],\n"
        @"                     uint tid [[thread_position_in_grid]]) {\n"
        @"    if (tid == 0) outBuf[idx] = in0[0] ^ 0xA5A50000u;\n"
        @"}\n";
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
    CHECK(lib != nil, "compile hcache shader failed: %s", err ? err.localizedDescription.UTF8String : "?");
    id<MTLFunction> fn = [lib newFunctionWithName:@"read_one"];
    id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithFunction:fn error:&err];
    COMPAT_RELEASE(fn);
    COMPAT_RELEASE(lib);
    CHECK(pso != nil, "create hcache PSO failed");

    const uint32_t N = 1536u;
    NSMutableArray<id<MTLBuffer>> *bufs = [[NSMutableArray alloc] initWithCapacity:N];
    CHECK(bufs != nil, "alloc NSMutableArray");
    for (uint32_t i = 0; i < N; i++) {
        id<MTLBuffer> b = [dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
        CHECK(b != nil, "alloc buf %u", i);
        *(uint32_t *)[b contents] = 0x10000000u + i * 7u;
        [bufs addObject:b];
        COMPAT_RELEASE(b);
    }
    id<MTLBuffer> outBuf = [dev newBufferWithLength:(NSUInteger)N * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    memset([outBuf contents], 0, (size_t)N * sizeof(uint32_t));

    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 256u * 1024u);
    DeckMTL4CmdBeginComputePass *cp = (DeckMTL4CmdBeginComputePass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
    cp->wait_queue_stages = DECK_MTL4_STAGE_ALL;
    cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
    cp->wait_visibility = DECK_MTL4_VIS_DEVICE;

    DeckMTL4CmdSetPSO *sp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp));
    sp->pso = COMPAT_HANDLE(pso);
    sp->tg_width = 1; sp->tg_height = 1; sp->tg_depth = 1;

    DeckMTL4CmdSetBuffer *bo = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*bo));
    bo->stage = DECK_MTL4_SHADER_COMPUTE;
    bo->index = 1;
    bo->buffer_handle = COMPAT_HANDLE(outBuf);

    /* Bind each of 1536 distinct buffers twice to stress both miss & 2-way hit paths. */
    for (uint32_t pass = 0; pass < 2u; pass++) {
        for (uint32_t i = 0; i < N; i++) {
            DeckMTL4CmdSetBuffer *bi = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*bi));
            bi->stage = DECK_MTL4_SHADER_COMPUTE;
            bi->index = 0;
            bi->buffer_handle = COMPAT_HANDLE(bufs[i]);

            DeckMTL4CmdSetBytes *sb = (DeckMTL4CmdSetBytes *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*sb) + sizeof(uint32_t));
            sb->stage = DECK_MTL4_SHADER_COMPUTE;
            sb->index = 2;
            sb->length = sizeof(uint32_t);
            memcpy(sb + 1, &i, sizeof(uint32_t));

            DeckMTL4CmdDispatch *dp = (DeckMTL4CmdDispatch *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*dp));
            dp->gx = 1; dp->gy = 1; dp->gz = 1;
        }
    }
    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

    DeckMTL4BatchReq req;
    memset(&req, 0, sizeof(req));
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    int ok = deck_mtl4_execute_batch(q, &req);
    deck_mtl4_bb_destroy(&bb);

    uint32_t mismatches = 0;
    const uint32_t *got = (const uint32_t *)[outBuf contents];
    for (uint32_t i = 0; i < N; i++) {
        uint32_t exp = (0x10000000u + i * 7u) ^ 0xA5A50000u;
        if (got[i] != exp) mismatches++;
    }

    COMPAT_RELEASE(bufs);
    COMPAT_RELEASE(outBuf);
    COMPAT_RELEASE(pso);

    CHECK(ok == 1, "hcache 1536 batch failed reason=%u op=%u", req.out_fallback_reason, req.out_unsupported_op);
    CHECK(mismatches == 0u, "hcache 1536 mismatches=%u", mismatches);
    printf("  [PASS] caps=0x%llx, 1536 unique buffers x2 passes: 0 mismatches\n",
           (unsigned long long)caps.feature_flags);
    g_pass++;
    return 1;
}

/* ---- Test 2: Object + Mesh Shaders (Direct & Compute->Indirect + TGMem) - */
static int test_object_mesh_shaders(id<MTLDevice> dev, DeckMTL4Queue *q) {
    printf("--- Test 2: Object + Mesh Shaders (Direct & Compute->Indirect + 15360B TGMem) ---\n");
    NSString *src =
        @"#include <metal_stdlib>\n"
        @"using namespace metal;\n"
        @"struct ObjParams { float4 baseColor; uint pattern; };\n"
        @"struct MeshParams { float4 biasColor; };\n"
        @"struct MeshPayload { float4 color; };\n"
        @"struct MeshVOut { float4 pos [[position]]; float4 col; };\n"
        @"using OutMesh = metal::mesh<MeshVOut, void, 4, 2, topology::triangle>;\n"
        @"\n"
        @"kernel void prep_mesh_ind(device uint *ind [[buffer(0)]],\n"
        @"                          constant uint4 &dims [[buffer(1)]],\n"
        @"                          uint tid [[thread_position_in_grid]]) {\n"
        @"    if (tid == 0) { ind[0] = dims.x; ind[1] = dims.y; ind[2] = dims.z; }\n"
        @"}\n"
        @"\n"
        @"[[object]] void obj_main(constant ObjParams &op [[buffer(0)]],\n"
        @"                         threadgroup uchar *tgmem [[threadgroup(0)]],\n"
        @"                         object_data MeshPayload &payload [[payload]],\n"
        @"                         mesh_grid_properties mgp,\n"
        @"                         uint tid [[thread_index_in_threadgroup]]) {\n"
        @"    if (tid == 0) {\n"
        @"        tgmem[0] = (uchar)(op.pattern & 0xFFu);\n"
        @"        tgmem[15359] = (uchar)((op.pattern >> 8) & 0xFFu);\n"
        @"    }\n"
        @"    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
        @"    if (tid == 0) {\n"
        @"        float bonus = (float(tgmem[0]) + float(tgmem[15359])) / 1020.0f;\n"
        @"        payload.color = saturate(op.baseColor + float4(bonus, 0.0f, bonus * 0.5f, 0.0f));\n"
        @"        mgp.set_threadgroups_per_grid(uint3(1, 1, 1));\n"
        @"    }\n"
        @"}\n"
        @"\n"
        @"[[mesh]] void mesh_main(OutMesh outMesh,\n"
        @"                        const object_data MeshPayload &payload [[payload]],\n"
        @"                        constant MeshParams &mp [[buffer(0)]],\n"
        @"                        uint tid [[thread_index_in_threadgroup]]) {\n"
        @"    if (tid == 0) {\n"
        @"        float4 c = saturate(payload.color + mp.biasColor);\n"
        @"        outMesh.set_primitive_count(2);\n"
        @"        outMesh.set_vertex(0, { float4(-1.0f, -1.0f, 0.0f, 1.0f), c });\n"
        @"        outMesh.set_vertex(1, { float4( 1.0f, -1.0f, 0.0f, 1.0f), c });\n"
        @"        outMesh.set_vertex(2, { float4(-1.0f,  1.0f, 0.0f, 1.0f), c });\n"
        @"        outMesh.set_vertex(3, { float4( 1.0f,  1.0f, 0.0f, 1.0f), c });\n"
        @"        outMesh.set_index(0, 0); outMesh.set_index(1, 1); outMesh.set_index(2, 2);\n"
        @"        outMesh.set_index(3, 2); outMesh.set_index(4, 1); outMesh.set_index(5, 3);\n"
        @"    }\n"
        @"}\n"
        @"\n"
        @"fragment float4 fs_mesh(MeshVOut in [[stage_in]]) { return in.col; }\n";

    NSError *err = nil;
    MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
    opts.languageVersion = MTLLanguageVersion3_0;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:opts error:&err];
    COMPAT_RELEASE(opts);
    CHECK(lib != nil, "compile mesh shader failed: %s", err ? err.localizedDescription.UTF8String : "?");

    id<MTLFunction> fPrep = [lib newFunctionWithName:@"prep_mesh_ind"];
    id<MTLFunction> fObj  = [lib newFunctionWithName:@"obj_main"];
    id<MTLFunction> fMesh = [lib newFunctionWithName:@"mesh_main"];
    id<MTLFunction> fFrag = [lib newFunctionWithName:@"fs_mesh"];
    CHECK(fPrep && fObj && fMesh && fFrag, "missing mesh shader functions");

    id<MTLComputePipelineState> cpso = [dev newComputePipelineStateWithFunction:fPrep error:&err];
    CHECK(cpso != nil, "prep_mesh_ind PSO failed");

    MTLMeshRenderPipelineDescriptor *mpd = [[MTLMeshRenderPipelineDescriptor alloc] init];
    mpd.objectFunction = fObj;
    mpd.meshFunction = fMesh;
    mpd.fragmentFunction = fFrag;
    mpd.payloadMemoryLength = 16;
    mpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> rpso = [dev newRenderPipelineStateWithMeshDescriptor:mpd options:MTLPipelineOptionNone reflection:nil error:&err];
    COMPAT_RELEASE(mpd);
    COMPAT_RELEASE(fPrep); COMPAT_RELEASE(fObj); COMPAT_RELEASE(fMesh); COMPAT_RELEASE(fFrag); COMPAT_RELEASE(lib);
    CHECK(rpso != nil, "mesh PSO failed: %s", err ? err.localizedDescription.UTF8String : "?");

    const uint32_t W = 64u, H = 64u;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                  width:W height:H mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> rtM3  = [dev newTextureWithDescriptor:td];
    id<MTLTexture> rtM4D = [dev newTextureWithDescriptor:td];
    id<MTLTexture> rtM4I = [dev newTextureWithDescriptor:td];

    typedef struct { float c[4]; uint32_t pattern; uint32_t pad[3]; } ObjP;
    typedef struct { float b[4]; } MeshP;
    id<MTLBuffer> objBuf  = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLBuffer> meshBuf = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLBuffer> indBuf  = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
    ObjP *op = (ObjP *)((uint8_t *)[objBuf contents] + 64);
    op->c[0] = 0.25f; op->c[1] = 0.50f; op->c[2] = 0.15f; op->c[3] = 1.0f;
    op->pattern = 0x7F3Au;
    MeshP *mp = (MeshP *)((uint8_t *)[meshBuf contents] + 32);
    mp->b[0] = 0.10f; mp->b[1] = 0.20f; mp->b[2] = 0.30f; mp->b[3] = 0.0f;

    /* 1) Metal 3 golden reference */
    id<MTLCommandQueue> m3q = [dev newCommandQueue];
    {
        id<MTLCommandBuffer> cb = [m3q commandBuffer];
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = rtM3;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
        [re setRenderPipelineState:rpso];
        [re setObjectBuffer:objBuf offset:0 atIndex:0];
        [re setObjectBufferOffset:64 atIndex:0];
        [re setMeshBuffer:meshBuf offset:0 atIndex:0];
        [re setMeshBufferOffset:32 atIndex:0];
        [re setObjectThreadgroupMemoryLength:15360 atIndex:0];
        [re drawMeshThreadgroups:MTLSizeMake(1, 1, 1)
     threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1)
       threadsPerMeshThreadgroup:MTLSizeMake(1, 1, 1)];
        [re endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
    }

    uint8_t *pxM3  = (uint8_t *)calloc(W * H * 4u, 1);
    uint8_t *pxM4D = (uint8_t *)calloc(W * H * 4u, 1);
    uint8_t *pxM4I = (uint8_t *)calloc(W * H * 4u, 1);
    [rtM3 getBytes:pxM3 bytesPerRow:W * 4u fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
    CHECK(pxM3[0] > 80 && pxM3[1] > 150 && pxM3[2] > 100,
          "M3 mesh reference unexpected pixel (%u,%u,%u,%u)", pxM3[0], pxM3[1], pxM3[2], pxM3[3]);

    /* 2) Metal 4 Binary Stream: Direct drawMeshThreadgroups */
    {
        DeckMTL4BatchBuilder bb;
        deck_mtl4_bb_init_heap(&bb, 4096);
        DeckMTL4CmdBeginRenderPass *rp = (DeckMTL4CmdBeginRenderPass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->hdr.flags = 1u;
        rp->colors[0].texture = COMPAT_HANDLE(rtM4D);
        rp->colors[0].load_action = MTLLoadActionClear;
        rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_a = 1.0;
        DeckMTL4CmdSetPSO *sp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = COMPAT_HANDLE(rpso);
        DeckMTL4CmdSetBuffer *ob = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*ob));
        ob->stage = DECK_MTL4_SHADER_OBJECT; ob->index = 0; ob->buffer_handle = COMPAT_HANDLE(objBuf); ob->offset = 0;
        DeckMTL4CmdSetBufferOffset *obo = (DeckMTL4CmdSetBufferOffset *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER_OFFSET, sizeof(*obo));
        obo->stage = DECK_MTL4_SHADER_OBJECT; obo->index = 0; obo->offset = 64;
        DeckMTL4CmdSetBuffer *mb = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*mb));
        mb->stage = DECK_MTL4_SHADER_MESH; mb->index = 0; mb->buffer_handle = COMPAT_HANDLE(meshBuf); mb->offset = 0;
        DeckMTL4CmdSetBufferOffset *mbo = (DeckMTL4CmdSetBufferOffset *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER_OFFSET, sizeof(*mbo));
        mbo->stage = DECK_MTL4_SHADER_MESH; mbo->index = 0; mbo->offset = 32;
        DeckMTL4CmdDrawMesh *dm = (DeckMTL4CmdDrawMesh *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW_MESH, sizeof(*dm));
        dm->gx = 1; dm->gy = 1; dm->gz = 1;
        dm->ogx = 1; dm->ogy = 1; dm->ogz = 1;
        dm->mgx = 1; dm->mgy = 1; dm->mgz = 1;
        dm->obj_tg_mem_len = 15360;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4BatchReq req;
        memset(&req, 0, sizeof(req));
        req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
        req.cmds_bytes = (uint64_t)bb.used;
        req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        int ok = deck_mtl4_execute_batch(q, &req);
        deck_mtl4_bb_destroy(&bb);
        CHECK(ok == 1, "M4 direct mesh failed reason=%u op=%u", req.out_fallback_reason, req.out_unsupported_op);
        [rtM4D getBytes:pxM4D bytesPerRow:W * 4u fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        CHECK(memcmp(pxM3, pxM4D, W * H * 4u) == 0, "M4 direct mesh pixel mismatch vs M3");
    }

    /* 3) Metal 4 Binary Stream: Compute populates indBuf -> Indirect Mesh Draw (verifies STAGE_OBJECT|STAGE_MESH barrier) */
    memset([indBuf contents], 0, 64);
    {
        DeckMTL4BatchBuilder bb;
        deck_mtl4_bb_init_heap(&bb, 4096);
        DeckMTL4CmdBeginComputePass *cp = (DeckMTL4CmdBeginComputePass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
        cp->wait_queue_stages = DECK_MTL4_STAGE_ALL;
        cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
        cp->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdSetPSO *csp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*csp));
        csp->pso = COMPAT_HANDLE(cpso); csp->tg_width = 1; csp->tg_height = 1; csp->tg_depth = 1;
        DeckMTL4CmdSetBuffer *cb0 = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*cb0));
        cb0->stage = DECK_MTL4_SHADER_COMPUTE; cb0->index = 0; cb0->buffer_handle = COMPAT_HANDLE(indBuf); cb0->offset = 16;
        uint32_t dims[4] = { 1, 1, 1, 0 };
        DeckMTL4CmdSetBytes *csb = (DeckMTL4CmdSetBytes *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*csb) + sizeof(dims));
        csb->stage = DECK_MTL4_SHADER_COMPUTE; csb->index = 1; csb->length = sizeof(dims);
        memcpy(csb + 1, dims, sizeof(dims));
        DeckMTL4CmdDispatch *cdp = (DeckMTL4CmdDispatch *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*cdp));
        cdp->gx = 1; cdp->gy = 1; cdp->gz = 1;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4CmdBeginRenderPass *rp = (DeckMTL4CmdBeginRenderPass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->hdr.flags = 1u; /* triggers OBJECT | MESH in default wait_before_stages */
        rp->wait_queue_stages = DECK_MTL4_STAGE_DISPATCH;
        rp->wait_before_stages = 0; /* verify default includes OBJECT | MESH */
        rp->wait_visibility = DECK_MTL4_VIS_DEVICE;
        rp->colors[0].texture = COMPAT_HANDLE(rtM4I);
        rp->colors[0].load_action = MTLLoadActionClear;
        rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_a = 1.0;
        DeckMTL4CmdSetPSO *sp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = COMPAT_HANDLE(rpso);
        DeckMTL4CmdSetBuffer *ob = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*ob));
        ob->stage = DECK_MTL4_SHADER_OBJECT; ob->index = 0; ob->buffer_handle = COMPAT_HANDLE(objBuf); ob->offset = 64;
        DeckMTL4CmdSetBuffer *mb = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*mb));
        mb->stage = DECK_MTL4_SHADER_MESH; mb->index = 0; mb->buffer_handle = COMPAT_HANDLE(meshBuf); mb->offset = 32;
        DeckMTL4CmdDrawMeshIndirect *dmi = (DeckMTL4CmdDrawMeshIndirect *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW_MESH_INDIRECT, sizeof(*dmi));
        dmi->indirect_buffer_handle = COMPAT_HANDLE(indBuf);
        dmi->indirect_offset = 16;
        dmi->ogx = 1; dmi->ogy = 1; dmi->ogz = 1;
        dmi->mgx = 1; dmi->mgy = 1; dmi->mgz = 1;
        dmi->obj_tg_mem_len = 15360;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4BatchReq req;
        memset(&req, 0, sizeof(req));
        req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
        req.cmds_bytes = (uint64_t)bb.used;
        req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        int ok = deck_mtl4_execute_batch(q, &req);
        deck_mtl4_bb_destroy(&bb);
        CHECK(ok == 1, "M4 indirect mesh failed reason=%u op=%u", req.out_fallback_reason, req.out_unsupported_op);
        [rtM4I getBytes:pxM4I bytesPerRow:W * 4u fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        CHECK(memcmp(pxM3, pxM4I, W * H * 4u) == 0, "M4 indirect mesh pixel mismatch vs M3");
    }

#if defined(DECK_MTL4_ENABLE_WMT_TRANSLATOR)
    /* 4) WMT path (both DIRECT=1 and LEGACY=0): Compute -> Indirect Mesh with reserved[1]==0x7e55 */
    for (int mode = 0; mode < 2; mode++) {
        deck_mtl4_set_wmt_direct(mode);
        memset([indBuf contents], 0, 64);
        id<MTLTexture> rtWmt = [dev newTextureWithDescriptor:td];

        struct wmtcmd_compute_setpso c0 = {0};
        struct wmtcmd_compute_setbuffer c1 = {0};
        struct wmtcmd_compute_setbytes c2 = {0};
        struct wmtcmd_compute_dispatch c3 = {0};
        uint32_t dims[4] = { 1, 1, 1, 0 };
        c0.type = WMTComputeCommandSetPSO; c0.pso = COMPAT_HANDLE(cpso); c0.threadgroup_size = (struct WMTSize){1,1,1}; c0.next.ptr = &c1;
        c1.type = WMTComputeCommandSetBuffer; c1.index = 0; c1.buffer = COMPAT_HANDLE(indBuf); c1.offset = 16; c1.next.ptr = &c2;
        c2.type = WMTComputeCommandSetBytes; c2.index = 1; c2.bytes.ptr = dims; c2.length = sizeof(dims); c2.next.ptr = &c3;
        c3.type = WMTComputeCommandDispatch; c3.size = (struct WMTSize){1,1,1}; c3.next.ptr = NULL;

        struct WMTRenderPassInfo rpi;
        memset(&rpi, 0, sizeof(rpi));
        rpi.colors[0].texture = COMPAT_HANDLE(rtWmt);
        rpi.colors[0].load_action = (enum WMTLoadAction)MTLLoadActionClear;
        rpi.colors[0].store_action = (enum WMTStoreAction)MTLStoreActionStore;
        rpi.colors[0].clear_color.a = 1.0;

        struct wmtcmd_render_setpso r0 = {0};
        struct wmtcmd_render_setbuffer r1 = {0}, r3 = {0};
        struct wmtcmd_render_setbufferoffset r2 = {0}, r4 = {0};
        struct wmtcmd_render_draw_meshthreadgroups_indirect r5 = {0};
        r0.type = WMTRenderCommandSetPSO; r0.pso = COMPAT_HANDLE(rpso); r0.next.ptr = &r1;
        r1.type = WMTRenderCommandSetObjectBuffer; r1.index = 0; r1.buffer = COMPAT_HANDLE(objBuf); r1.offset = 0; r1.next.ptr = &r2;
        r2.type = WMTRenderCommandSetObjectBufferOffset; r2.index = 0; r2.offset = 64; r2.next.ptr = &r3;
        r3.type = WMTRenderCommandSetMeshBuffer; r3.index = 0; r3.buffer = COMPAT_HANDLE(meshBuf); r3.offset = 0; r3.next.ptr = &r4;
        r4.type = WMTRenderCommandSetMeshBufferOffset; r4.index = 0; r4.offset = 32; r4.next.ptr = &r5;
        r5.type = WMTRenderCommandDrawMeshThreadgroupsIndirect;
        r5.reserved[0] = 15360u;
        r5.reserved[1] = 0x7e55u;
        r5.indirect_args_buffer = COMPAT_HANDLE(indBuf);
        r5.indirect_args_offset = 16;
        r5.object_threadgroup_size = (struct WMTSize){1,1,1};
        r5.mesh_threadgroup_size = (struct WMTSize){1,1,1};
        r5.next.ptr = NULL;

        DeckMTL4WmtSegment segs[2];
        memset(segs, 0, sizeof(segs));
        segs[0].kind = DECK_MTL4_WMT_SEG_COMPUTE;
        segs[0].cmd_head_ptr = (uint64_t)(uintptr_t)&c0;
        segs[1].kind = DECK_MTL4_WMT_SEG_RENDER;
        segs[1].render_pass_ptr = (uint64_t)(uintptr_t)&rpi;
        segs[1].cmd_head_ptr = (uint64_t)(uintptr_t)&r0;

        DeckMTL4WmtBatchReq wreq;
        memset(&wreq, 0, sizeof(wreq));
        wreq.segments_ptr = (uint64_t)(uintptr_t)segs;
        wreq.segment_count = 2;
        wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        int ok = deck_mtl4_execute_wmt_batch(q, &wreq);
        uint8_t *pxWmt = (uint8_t *)calloc(W * H * 4u, 1);
        [rtWmt getBytes:pxWmt bytesPerRow:W * 4u fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        int match = (memcmp(pxM3, pxWmt, W * H * 4u) == 0);
        free(pxWmt);
        COMPAT_RELEASE(rtWmt);
        CHECK(ok == 1, "WMT mesh (direct=%d) failed reason=%u op=%u", mode, wreq.out_fallback_reason, wreq.out_unsupported_op);
        CHECK(match, "WMT mesh (direct=%d) pixel mismatch vs M3", mode);

        /* 4b) Audit regression #2: Pass 1 binds Object/Mesh buffers; Pass 2 in the SAME
         *     WMT batch omits re-binding and relies on persistent arg_tbls[3/4] re-bind. */
        id<MTLTexture> rtP1 = [dev newTextureWithDescriptor:td];
        id<MTLTexture> rtP2 = [dev newTextureWithDescriptor:td];
        struct WMTRenderPassInfo rpi1 = {0}, rpi2 = {0};
        rpi1.colors[0].texture = COMPAT_HANDLE(rtP1);
        rpi1.colors[0].load_action = (enum WMTLoadAction)MTLLoadActionClear;
        rpi1.colors[0].store_action = (enum WMTStoreAction)MTLStoreActionStore;
        rpi1.colors[0].clear_color.a = 1.0;
        rpi2.colors[0].texture = COMPAT_HANDLE(rtP2);
        rpi2.colors[0].load_action = (enum WMTLoadAction)MTLLoadActionClear;
        rpi2.colors[0].store_action = (enum WMTStoreAction)MTLStoreActionStore;
        rpi2.colors[0].clear_color.a = 1.0;

        struct wmtcmd_render_setpso p1_pso = {0}, p2_pso = {0};
        struct wmtcmd_render_setbuffer p1_ob = {0}, p1_mb = {0};
        struct wmtcmd_render_setbufferoffset p1_obo = {0}, p1_mbo = {0};
        struct wmtcmd_render_draw_meshthreadgroups p1_dm = {0}, p2_dm = {0};
        p1_pso.type = WMTRenderCommandSetPSO; p1_pso.pso = COMPAT_HANDLE(rpso); p1_pso.next.ptr = &p1_ob;
        p1_ob.type = WMTRenderCommandSetObjectBuffer; p1_ob.index = 0; p1_ob.buffer = COMPAT_HANDLE(objBuf); p1_ob.offset = 0; p1_ob.next.ptr = &p1_obo;
        p1_obo.type = WMTRenderCommandSetObjectBufferOffset; p1_obo.index = 0; p1_obo.offset = 64; p1_obo.next.ptr = &p1_mb;
        p1_mb.type = WMTRenderCommandSetMeshBuffer; p1_mb.index = 0; p1_mb.buffer = COMPAT_HANDLE(meshBuf); p1_mb.offset = 0; p1_mb.next.ptr = &p1_mbo;
        p1_mbo.type = WMTRenderCommandSetMeshBufferOffset; p1_mbo.index = 0; p1_mbo.offset = 32; p1_mbo.next.ptr = &p1_dm;
        p1_dm.type = WMTRenderCommandDrawMeshThreadgroups;
        p1_dm.reserved[0] = 15360u; p1_dm.reserved[1] = 0x7e55u;
        p1_dm.threadgroup_per_grid = (struct WMTSize){1,1,1};
        p1_dm.object_threadgroup_size = (struct WMTSize){1,1,1};
        p1_dm.mesh_threadgroup_size = (struct WMTSize){1,1,1};
        p1_dm.next.ptr = NULL;

        /* Pass 2 intentionally sets ONLY PSO + DrawMeshThreadgroups (no Object/Mesh buffer binds!) */
        p2_pso.type = WMTRenderCommandSetPSO; p2_pso.pso = COMPAT_HANDLE(rpso); p2_pso.next.ptr = &p2_dm;
        p2_dm.type = WMTRenderCommandDrawMeshThreadgroups;
        p2_dm.reserved[0] = 15360u; p2_dm.reserved[1] = 0x7e55u;
        p2_dm.threadgroup_per_grid = (struct WMTSize){1,1,1};
        p2_dm.object_threadgroup_size = (struct WMTSize){1,1,1};
        p2_dm.mesh_threadgroup_size = (struct WMTSize){1,1,1};
        p2_dm.next.ptr = NULL;

        DeckMTL4WmtSegment psegs[2];
        memset(psegs, 0, sizeof(psegs));
        psegs[0].kind = DECK_MTL4_WMT_SEG_RENDER;
        psegs[0].render_pass_ptr = (uint64_t)(uintptr_t)&rpi1;
        psegs[0].cmd_head_ptr = (uint64_t)(uintptr_t)&p1_pso;
        psegs[1].kind = DECK_MTL4_WMT_SEG_RENDER;
        psegs[1].render_pass_ptr = (uint64_t)(uintptr_t)&rpi2;
        psegs[1].cmd_head_ptr = (uint64_t)(uintptr_t)&p2_pso;

        DeckMTL4WmtBatchReq preq;
        memset(&preq, 0, sizeof(preq));
        preq.segments_ptr = (uint64_t)(uintptr_t)psegs;
        preq.segment_count = 2;
        preq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        int pok = deck_mtl4_execute_wmt_batch(q, &preq);
        uint8_t *pxP1 = (uint8_t *)calloc(W * H * 4u, 1);
        uint8_t *pxP2 = (uint8_t *)calloc(W * H * 4u, 1);
        [rtP1 getBytes:pxP1 bytesPerRow:W * 4u fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        [rtP2 getBytes:pxP2 bytesPerRow:W * 4u fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        int matchP1 = (memcmp(pxM3, pxP1, W * H * 4u) == 0);
        int matchP2 = (memcmp(pxM3, pxP2, W * H * 4u) == 0);
        free(pxP1); free(pxP2);
        COMPAT_RELEASE(rtP1); COMPAT_RELEASE(rtP2);
        CHECK(pok == 1, "WMT persistent mesh 2-pass (direct=%d) failed reason=%u op=%u",
              mode, preq.out_fallback_reason, preq.out_unsupported_op);
        CHECK(matchP1 && matchP2, "WMT persistent mesh 2-pass (direct=%d) mismatch (p1=%d p2=%d)",
              mode, matchP1, matchP2);
    }
    deck_mtl4_set_wmt_direct(-1);
#endif

    free(pxM3); free(pxM4D); free(pxM4I);
    COMPAT_RELEASE(m3q);
    COMPAT_RELEASE(objBuf); COMPAT_RELEASE(meshBuf); COMPAT_RELEASE(indBuf);
    COMPAT_RELEASE(rtM3); COMPAT_RELEASE(rtM4D); COMPAT_RELEASE(rtM4I);
    COMPAT_RELEASE(rpso); COMPAT_RELEASE(cpso);
    printf("  [PASS] Object+Mesh direct & Compute->Indirect (15360B obj TG mem): 0 pixel diff vs M3\n");
    g_pass++;
    return 1;
}

/* ---- Test 3: macOS/iOS 27 MetalFX Temporal V2 Subrect Offsets + Hygiene - */
static void compat_upload_tex(id<MTLCommandQueue> m3q, id<MTLBuffer> stg, id<MTLTexture> tex,
                              const void *src, uint32_t w, uint32_t h, uint32_t bpp) {
    size_t row = (size_t)w * bpp;
    size_t tot = row * h;
    memcpy([stg contents], src, tot);
    id<MTLCommandBuffer> cb = [m3q commandBuffer];
    id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
    [be copyFromBuffer:stg sourceOffset:0 sourceBytesPerRow:row sourceBytesPerImage:tot
            sourceSize:MTLSizeMake(w, h, 1) toTexture:tex destinationSlice:0 destinationLevel:0
     destinationOrigin:MTLOriginMake(0, 0, 0)];
    [be endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
}

static void compat_readback_tex(id<MTLCommandQueue> m3q, id<MTLTexture> tex, id<MTLBuffer> stg,
                                void *dst, uint32_t w, uint32_t h, uint32_t bpp) {
    size_t row = (size_t)w * bpp;
    size_t tot = row * h;
    id<MTLCommandBuffer> cb = [m3q commandBuffer];
    id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
    [be copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
             sourceSize:MTLSizeMake(w, h, 1) toBuffer:stg destinationOffset:0
    destinationBytesPerRow:row destinationBytesPerImage:tot];
    [be endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    memcpy(dst, [stg contents], tot);
}

static int test_fx_temporal_v2_subrect(id<MTLDevice> dev, DeckMTL4Queue *q) {
    printf("--- Test 3: MetalFX Temporal V2 Subrect Offsets + V2->V1 Cache Hygiene ---\n");
#if defined(__IPHONE_27_0) || defined(__MAC_27_0)
    if (@available(iOS 27.0, macOS 27.0, *)) {
        if (![MTLFXTemporalScalerDescriptor supportsDevice:dev] ||
            ![MTLFXTemporalScalerDescriptor respondsToSelector:@selector(supportsMetal4FX:)] ||
            ![MTLFXTemporalScalerDescriptor supportsMetal4FX:dev]) {
            printf("  [SKIP] Metal4FX not supported on this device\n");
            return 1;
        }
        const uint32_t inW = 64, inH = 48, outW = 128, outH = 96;
        const uint32_t atlasInW = 160, atlasInH = 128;
        const uint32_t atlasOutW = 256, atlasOutH = 192;
        const uint32_t cOffX = 48, cOffY = 36;
        const uint32_t dOffX = 32, dOffY = 24;
        const uint32_t mOffX = 16, mOffY = 12;
        const uint32_t oOffX = 64, oOffY = 48;

        id<MTLCommandQueue> m3q = [dev newCommandQueue];
        id<MTLBuffer> stgBuf = [dev newBufferWithLength:(size_t)atlasOutW * atlasOutH * 8u options:MTLResourceStorageModeShared];

        MTLTextureDescriptor *tdC = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                       width:atlasInW height:atlasInH mipmapped:NO];
        tdC.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        tdC.storageMode = MTLStorageModePrivate;

        MTLTextureDescriptor *tdD = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float
                                                                                       width:atlasInW height:atlasInH mipmapped:NO];
        tdD.usage = MTLTextureUsageShaderRead;
        tdD.storageMode = MTLStorageModePrivate;

        MTLTextureDescriptor *tdM = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG16Float
                                                                                       width:atlasInW height:atlasInH mipmapped:NO];
        tdM.usage = MTLTextureUsageShaderRead;
        tdM.storageMode = MTLStorageModePrivate;

        MTLTextureDescriptor *tdO = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                       width:atlasOutW height:atlasOutH mipmapped:NO];
        tdO.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        tdO.storageMode = MTLStorageModePrivate;

        id<MTLTexture> colorTex  = [dev newTextureWithDescriptor:tdC];
        id<MTLTexture> depthTex  = [dev newTextureWithDescriptor:tdD];
        id<MTLTexture> motionTex = [dev newTextureWithDescriptor:tdM];
        id<MTLTexture> outM3     = [dev newTextureWithDescriptor:tdO];
        id<MTLTexture> outM4V2   = [dev newTextureWithDescriptor:tdO];
        id<MTLTexture> outM3V1   = [dev newTextureWithDescriptor:tdO];
        id<MTLTexture> outM4V1   = [dev newTextureWithDescriptor:tdO];

        /* Populate input atlas: distinctive gradient inside subrect, bright pattern at (0,0) for V1 */
        uint16_t *colBuf = (uint16_t *)calloc((size_t)atlasInW * atlasInH * 4u, sizeof(uint16_t));
        float    *depBuf = (float *)calloc((size_t)atlasInW * atlasInH, sizeof(float));
        uint16_t *motBuf = (uint16_t *)calloc((size_t)atlasInW * atlasInH * 2u, sizeof(uint16_t));
        for (uint32_t y = 0; y < atlasInH; y++) {
            for (uint32_t x = 0; x < atlasInW; x++) {
                size_t p = (size_t)y * atlasInW + x;
                /* Default: dark bluish-gray */
                colBuf[p * 4 + 0] = 0x2C00u; /* ~0.0625 */
                colBuf[p * 4 + 1] = 0x3000u; /* ~0.125 */
                colBuf[p * 4 + 2] = 0x3400u; /* ~0.25 */
                colBuf[p * 4 + 3] = 0x3C00u; /* 1.0 */
                depBuf[p] = 0.5f;
                motBuf[p * 2 + 0] = 0;
                motBuf[p * 2 + 1] = 0;
                /* V1 region [0..inW, 0..inH): green-tinted pattern */
                if (x < inW && y < inH) {
                    colBuf[p * 4 + 0] = 0x3000u; /* 0.125 */
                    colBuf[p * 4 + 1] = 0x3A00u; /* 0.75 */
                    colBuf[p * 4 + 2] = 0x3400u; /* 0.25 */
                }
                /* V2 subrect [cOffX..cOffX+inW, cOffY..cOffY+inH): warm red/orange pattern */
                if (x >= cOffX && x < cOffX + inW && y >= cOffY && y < cOffY + inH) {
                    colBuf[p * 4 + 0] = 0x3B00u; /* 0.875 */
                    colBuf[p * 4 + 1] = 0x3600u; /* 0.375 */
                    colBuf[p * 4 + 2] = 0x2E00u; /* ~0.09 */
                }
            }
        }
        compat_upload_tex(m3q, stgBuf, colorTex,  colBuf, atlasInW, atlasInH, 8u);
        compat_upload_tex(m3q, stgBuf, depthTex,  depBuf, atlasInW, atlasInH, 4u);
        compat_upload_tex(m3q, stgBuf, motionTex, motBuf, atlasInW, atlasInH, 4u);
        free(colBuf); free(depBuf); free(motBuf);

        /* Pre-fill output atlases with sentinel half4(0.5, 0.25, 0.75, 1.0) = (0x3800, 0x3400, 0x3A00, 0x3C00) */
        const uint16_t sent[4] = { 0x3800u, 0x3400u, 0x3A00u, 0x3C00u };
        uint16_t *initOut = (uint16_t *)malloc((size_t)atlasOutW * atlasOutH * 4u * sizeof(uint16_t));
        for (size_t i = 0; i < (size_t)atlasOutW * atlasOutH; i++) {
            initOut[i * 4 + 0] = sent[0]; initOut[i * 4 + 1] = sent[1];
            initOut[i * 4 + 2] = sent[2]; initOut[i * 4 + 3] = sent[3];
        }
        compat_upload_tex(m3q, stgBuf, outM3,   initOut, atlasOutW, atlasOutH, 8u);
        compat_upload_tex(m3q, stgBuf, outM4V2, initOut, atlasOutW, atlasOutH, 8u);
        compat_upload_tex(m3q, stgBuf, outM3V1, initOut, atlasOutW, atlasOutH, 8u);
        compat_upload_tex(m3q, stgBuf, outM4V1, initOut, atlasOutW, atlasOutH, 8u);
        free(initOut);

        /* 1) Metal 3 golden reference (V2 with offsets, then V1 with zero offsets) */
        MTLFXTemporalScalerDescriptor *fxd = [[MTLFXTemporalScalerDescriptor alloc] init];
        fxd.colorTextureFormat = MTLPixelFormatRGBA16Float;
        fxd.depthTextureFormat = MTLPixelFormatR32Float;
        fxd.motionTextureFormat = MTLPixelFormatRG16Float;
        fxd.outputTextureFormat = MTLPixelFormatRGBA16Float;
        fxd.inputWidth = inW; fxd.inputHeight = inH;
        fxd.outputWidth = outW; fxd.outputHeight = outH;
        fxd.autoExposureEnabled = YES;
        fxd.requiresSynchronousInitialization = YES;
        id<MTLFXTemporalScaler> m3sc = [fxd newTemporalScalerWithDevice:dev];
        COMPAT_RELEASE(fxd);
        CHECK(m3sc != nil, "M3 MTLFXTemporalScaler creation failed");
        CHECK([m3sc respondsToSelector:@selector(setColorContentOffsetX:)], "M3 scaler missing OS 27 offset selectors");

        for (int frame = 0; frame < 2; frame++) {
            id<MTLCommandBuffer> cb = [m3q commandBuffer];
            m3sc.colorTexture = colorTex;
            m3sc.depthTexture = depthTex;
            m3sc.motionTexture = motionTex;
            m3sc.outputTexture = outM3;
            m3sc.colorContentOffsetX = cOffX; m3sc.colorContentOffsetY = cOffY;
            m3sc.depthContentOffsetX = dOffX; m3sc.depthContentOffsetY = dOffY;
            m3sc.motionContentOffsetX = mOffX; m3sc.motionContentOffsetY = mOffY;
            m3sc.outputOffsetX = oOffX; m3sc.outputOffsetY = oOffY;
            m3sc.inputContentWidth = inW; m3sc.inputContentHeight = inH;
            m3sc.motionVectorScaleX = 1.0f; m3sc.motionVectorScaleY = 1.0f;
            m3sc.preExposure = 1.0f;
            m3sc.reset = (frame == 0);
            [m3sc encodeToCommandBuffer:cb];
            [cb commit];
            [cb waitUntilCompleted];
        }
        /* M3 V1 reference at (0,0) */
        {
            id<MTLCommandBuffer> cb = [m3q commandBuffer];
            m3sc.colorTexture = colorTex;
            m3sc.depthTexture = depthTex;
            m3sc.motionTexture = motionTex;
            m3sc.outputTexture = outM3V1;
            m3sc.colorContentOffsetX = 0; m3sc.colorContentOffsetY = 0;
            m3sc.depthContentOffsetX = 0; m3sc.depthContentOffsetY = 0;
            m3sc.motionContentOffsetX = 0; m3sc.motionContentOffsetY = 0;
            m3sc.outputOffsetX = 0; m3sc.outputOffsetY = 0;
            m3sc.inputContentWidth = inW; m3sc.inputContentHeight = inH;
            m3sc.motionVectorScaleX = 1.0f; m3sc.motionVectorScaleY = 1.0f;
            m3sc.preExposure = 1.0f;
            m3sc.reset = YES;
            [m3sc encodeToCommandBuffer:cb];
            [cb commit];
            [cb waitUntilCompleted];
        }

        /* 2) Metal 4 V2 via binary stream (2 frames, non-zero subrect offsets) */
        for (int frame = 0; frame < 2; frame++) {
            DeckMTL4BatchBuilder bb;
            deck_mtl4_bb_init_heap(&bb, 1024);
            DeckMTL4CmdFXTemporalV2 *cmd = (DeckMTL4CmdFXTemporalV2 *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_FX_TEMPORAL_V2, sizeof(*cmd));
            cmd->seg.base.color_tex = COMPAT_HANDLE(colorTex);
            cmd->seg.base.depth_tex = COMPAT_HANDLE(depthTex);
            cmd->seg.base.motion_tex = COMPAT_HANDLE(motionTex);
            cmd->seg.base.output_tex = COMPAT_HANDLE(outM4V2);
            cmd->seg.base.color_format = (uint32_t)MTLPixelFormatRGBA16Float;
            cmd->seg.base.depth_format = (uint32_t)MTLPixelFormatR32Float;
            cmd->seg.base.motion_format = (uint32_t)MTLPixelFormatRG16Float;
            cmd->seg.base.output_format = (uint32_t)MTLPixelFormatRGBA16Float;
            cmd->seg.base.input_width = inW; cmd->seg.base.input_height = inH;
            cmd->seg.base.output_width = outW; cmd->seg.base.output_height = outH;
            cmd->seg.base.input_content_width = inW; cmd->seg.base.input_content_height = inH;
            cmd->seg.base.motion_scale_x = 1.0f; cmd->seg.base.motion_scale_y = 1.0f;
            cmd->seg.base.pre_exposure = 1.0f;
            cmd->seg.base.flags = DECK_MTL4_FX_FLAG_AUTO_EXPOSURE | (frame == 0 ? DECK_MTL4_FX_FLAG_RESET : 0u);
            cmd->seg.color_off_x = cOffX; cmd->seg.color_off_y = cOffY;
            cmd->seg.depth_off_x = dOffX; cmd->seg.depth_off_y = dOffY;
            cmd->seg.motion_off_x = mOffX; cmd->seg.motion_off_y = mOffY;
            cmd->seg.output_off_x = oOffX; cmd->seg.output_off_y = oOffY;

            DeckMTL4BatchReq req;
            memset(&req, 0, sizeof(req));
            req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
            req.cmds_bytes = (uint64_t)bb.used;
            req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            int ok = deck_mtl4_execute_batch(q, &req);
            deck_mtl4_bb_destroy(&bb);
            CHECK(ok == 1, "M4 FX_TEMPORAL_V2 frame %d failed reason=%u op=%u", frame, req.out_fallback_reason, req.out_unsupported_op);
        }

        /* 3) V2 -> V1 cache hygiene: same scaler cache key, V1 command (zero offsets) */
        {
            DeckMTL4BatchBuilder bb;
            deck_mtl4_bb_init_heap(&bb, 1024);
            DeckMTL4CmdFXTemporal *cmd = (DeckMTL4CmdFXTemporal *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_FX_TEMPORAL, sizeof(*cmd));
            cmd->seg.color_tex = COMPAT_HANDLE(colorTex);
            cmd->seg.depth_tex = COMPAT_HANDLE(depthTex);
            cmd->seg.motion_tex = COMPAT_HANDLE(motionTex);
            cmd->seg.output_tex = COMPAT_HANDLE(outM4V1);
            cmd->seg.color_format = (uint32_t)MTLPixelFormatRGBA16Float;
            cmd->seg.depth_format = (uint32_t)MTLPixelFormatR32Float;
            cmd->seg.motion_format = (uint32_t)MTLPixelFormatRG16Float;
            cmd->seg.output_format = (uint32_t)MTLPixelFormatRGBA16Float;
            cmd->seg.input_width = inW; cmd->seg.input_height = inH;
            cmd->seg.output_width = outW; cmd->seg.output_height = outH;
            cmd->seg.input_content_width = inW; cmd->seg.input_content_height = inH;
            cmd->seg.motion_scale_x = 1.0f; cmd->seg.motion_scale_y = 1.0f;
            cmd->seg.pre_exposure = 1.0f;
            cmd->seg.flags = DECK_MTL4_FX_FLAG_AUTO_EXPOSURE | DECK_MTL4_FX_FLAG_RESET;

            DeckMTL4BatchReq req;
            memset(&req, 0, sizeof(req));
            req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
            req.cmds_bytes = (uint64_t)bb.used;
            req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            int ok = deck_mtl4_execute_batch(q, &req);
            deck_mtl4_bb_destroy(&bb);
            CHECK(ok == 1, "M4 FX_TEMPORAL V1 reuse failed reason=%u op=%u", req.out_fallback_reason, req.out_unsupported_op);
        }

        /* Read back and compare V2 subrect + untouched border + V1 reuse */
        uint16_t *pM3   = (uint16_t *)malloc((size_t)atlasOutW * atlasOutH * 8u);
        uint16_t *pM4V2 = (uint16_t *)malloc((size_t)atlasOutW * atlasOutH * 8u);
        uint16_t *pM3V1 = (uint16_t *)malloc((size_t)atlasOutW * atlasOutH * 8u);
        uint16_t *pM4V1 = (uint16_t *)malloc((size_t)atlasOutW * atlasOutH * 8u);
        compat_readback_tex(m3q, outM3,   stgBuf, pM3,   atlasOutW, atlasOutH, 8u);
        compat_readback_tex(m3q, outM4V2, stgBuf, pM4V2, atlasOutW, atlasOutH, 8u);
        compat_readback_tex(m3q, outM3V1, stgBuf, pM3V1, atlasOutW, atlasOutH, 8u);
        compat_readback_tex(m3q, outM4V1, stgBuf, pM4V1, atlasOutW, atlasOutH, 8u);

        uint64_t v2_border_corrupt = 0, v2_sub_diffs = 0, v2_sub_changed = 0;
        uint64_t v1_border_corrupt = 0, v1_sub_diffs = 0, v1_sub_changed = 0;
        for (uint32_t y = 0; y < atlasOutH; y++) {
            for (uint32_t x = 0; x < atlasOutW; x++) {
                size_t p = ((size_t)y * atlasOutW + x) * 4u;
                int inV2 = (x >= oOffX && x < oOffX + outW && y >= oOffY && y < oOffY + outH);
                if (!inV2) {
                    if (memcmp(&pM4V2[p], sent, 8) != 0) v2_border_corrupt++;
                } else {
                    if (memcmp(&pM4V2[p], sent, 8) != 0) v2_sub_changed++;
                    if (memcmp(&pM3[p], &pM4V2[p], 8) != 0) v2_sub_diffs++;
                }
                int inV1 = (x < outW && y < outH);
                if (!inV1) {
                    if (memcmp(&pM4V1[p], sent, 8) != 0) v1_border_corrupt++;
                } else {
                    if (memcmp(&pM4V1[p], sent, 8) != 0) v1_sub_changed++;
                    if (memcmp(&pM3V1[p], &pM4V1[p], 8) != 0) v1_sub_diffs++;
                }
            }
        }
        CHECK(v2_sub_changed > (uint64_t)outW * outH / 2u, "V2 subrect not written (%llu)", (unsigned long long)v2_sub_changed);
        CHECK(v2_border_corrupt == 0u, "V2 corrupted %llu sentinel border pixels", (unsigned long long)v2_border_corrupt);
        CHECK(v2_sub_diffs == 0u, "V2 differed from M3 on %llu subrect pixels", (unsigned long long)v2_sub_diffs);
        CHECK(v1_sub_changed > (uint64_t)outW * outH / 2u, "V1 reuse subrect not written (%llu)", (unsigned long long)v1_sub_changed);
        CHECK(v1_border_corrupt == 0u, "V1 reuse leaked offsets into %llu border pixels", (unsigned long long)v1_border_corrupt);
        CHECK(v1_sub_diffs == 0u, "V1 reuse differed from M3 V1 on %llu pixels", (unsigned long long)v1_sub_diffs);

#if defined(DECK_MTL4_ENABLE_WMT_TRANSLATOR)
        /* 4) Verify WMT DECK_MTL4_WMT_SEG_FX_TEMPORAL_V2 in both DIRECT=1 and LEGACY=0 */
        for (int mode = 0; mode <= 1; mode++) {
            deck_mtl4_set_wmt_direct(mode);
            id<MTLTexture> outWmt = [dev newTextureWithDescriptor:tdO];
            uint16_t *initW = (uint16_t *)malloc((size_t)atlasOutW * atlasOutH * 4u * sizeof(uint16_t));
            for (size_t i = 0; i < (size_t)atlasOutW * atlasOutH; i++) {
                initW[i * 4 + 0] = sent[0]; initW[i * 4 + 1] = sent[1];
                initW[i * 4 + 2] = sent[2]; initW[i * 4 + 3] = sent[3];
            }
            compat_upload_tex(m3q, stgBuf, outWmt, initW, atlasOutW, atlasOutH, 8u);
            free(initW);

            for (int frame = 0; frame < 2; frame++) {
                DeckMTL4FXTemporalSegV2 v2;
                memset(&v2, 0, sizeof(v2));
                v2.base.color_tex = COMPAT_HANDLE(colorTex);
                v2.base.depth_tex = COMPAT_HANDLE(depthTex);
                v2.base.motion_tex = COMPAT_HANDLE(motionTex);
                v2.base.output_tex = COMPAT_HANDLE(outWmt);
                v2.base.color_format = (uint32_t)MTLPixelFormatRGBA16Float;
                v2.base.depth_format = (uint32_t)MTLPixelFormatR32Float;
                v2.base.motion_format = (uint32_t)MTLPixelFormatRG16Float;
                v2.base.output_format = (uint32_t)MTLPixelFormatRGBA16Float;
                v2.base.input_width = inW; v2.base.input_height = inH;
                v2.base.output_width = outW; v2.base.output_height = outH;
                v2.base.input_content_width = inW; v2.base.input_content_height = inH;
                v2.base.motion_scale_x = 1.0f; v2.base.motion_scale_y = 1.0f;
                v2.base.pre_exposure = 1.0f;
                v2.base.flags = DECK_MTL4_FX_FLAG_AUTO_EXPOSURE | (frame == 0 ? DECK_MTL4_FX_FLAG_RESET : 0u);
                v2.color_off_x = cOffX; v2.color_off_y = cOffY;
                v2.depth_off_x = dOffX; v2.depth_off_y = dOffY;
                v2.motion_off_x = mOffX; v2.motion_off_y = mOffY;
                v2.output_off_x = oOffX; v2.output_off_y = oOffY;

                DeckMTL4WmtSegment seg = {0};
                seg.kind = DECK_MTL4_WMT_SEG_FX_TEMPORAL_V2;
                seg.cmd_head_ptr = (uint64_t)(uintptr_t)&v2;
                DeckMTL4WmtBatchReq wreq = {0};
                wreq.segments_ptr = (uint64_t)(uintptr_t)&seg;
                wreq.segment_count = 1;
                wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
                CHECK(deck_mtl4_execute_wmt_batch(q, &wreq) == 1,
                      "WMT FX_TEMPORAL_V2 direct=%d frame=%d failed reason=%u", mode, frame, wreq.out_fallback_reason);
            }
            uint16_t *pW = (uint16_t *)malloc((size_t)atlasOutW * atlasOutH * 8u);
            compat_readback_tex(m3q, outWmt, stgBuf, pW, atlasOutW, atlasOutH, 8u);
            uint64_t w_diff = 0;
            for (size_t i = 0; i < (size_t)atlasOutW * atlasOutH; i++) {
                if (memcmp(&pW[i * 4], &pM3[i * 4], 8) != 0) w_diff++;
            }
            free(pW);
            COMPAT_RELEASE(outWmt);
            CHECK(w_diff == 0u, "WMT FX_TEMPORAL_V2 direct=%d differed on %llu pixels vs M3", mode, (unsigned long long)w_diff);
        }
        deck_mtl4_set_wmt_direct(-1);
#endif
        free(pM3); free(pM4V2); free(pM3V1); free(pM4V1);
        COMPAT_RELEASE(stgBuf);
        COMPAT_RELEASE(m3q); COMPAT_RELEASE(m3sc);
        COMPAT_RELEASE(colorTex); COMPAT_RELEASE(depthTex); COMPAT_RELEASE(motionTex);
        COMPAT_RELEASE(outM3); COMPAT_RELEASE(outM4V2); COMPAT_RELEASE(outM3V1); COMPAT_RELEASE(outM4V1);

        printf("  [PASS] FX V2 subrect: 0/%u diffs vs M3, 0 border corrupt; V2->V1 cache reset: 0 diffs, 0 offset leak\n",
               outW * outH);
        g_pass++;
        return 1;
    }
#endif
    printf("  [SKIP] OS < 27\n");
    return 1;
}

/* ---- Test 4: MTL4CounterHeap Hardware GPU Timestamps -------------------- */
static int test_counter_heap_timestamps(id<MTLDevice> dev, DeckMTL4Queue *q) {
    printf("--- Test 4: MTL4CounterHeap Hardware GPU Timestamps ---\n");
    uint64_t freq = deck_mtl4_queue_timestamp_frequency(q);
    CHECK(freq > 0u, "queryTimestampFrequency returned 0");

    NSString *src =
        @"#include <metal_stdlib>\n"
        @"using namespace metal;\n"
        @"kernel void burn_fma(device float *buf [[buffer(0)]], uint tid [[thread_position_in_grid]]) {\n"
        @"    float v = float(tid & 255u) * 0.001f + 1.0f;\n"
        @"    for (uint k = 0; k < 512u; k++) v = fma(v, 1.0001f, 0.0003f);\n"
        @"    buf[tid] = v;\n"
        @"}\n";
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
    CHECK(lib != nil, "compile burn_fma failed");
    id<MTLFunction> fn = [lib newFunctionWithName:@"burn_fma"];
    id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithFunction:fn error:&err];
    COMPAT_RELEASE(fn); COMPAT_RELEASE(lib);
    CHECK(pso != nil, "create burn_fma PSO failed");

    const uint32_t elems = 256u * 1024u;
    id<MTLBuffer> workBuf = [dev newBufferWithLength:(NSUInteger)elems * sizeof(float) options:MTLResourceStorageModePrivate];
    id<MTLBuffer> tsBuf   = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLBuffer> copyBuf = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    memset([tsBuf contents], 0, 256);
    memset([copyBuf contents], 0, 256);

    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 4096);
    DeckMTL4CmdBeginComputePass *cp = (DeckMTL4CmdBeginComputePass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
    cp->wait_queue_stages = DECK_MTL4_STAGE_ALL;
    cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
    cp->wait_visibility = DECK_MTL4_VIS_DEVICE;

    DeckMTL4CmdWriteTimestamp *wt0 = (DeckMTL4CmdWriteTimestamp *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_WRITE_TIMESTAMP, sizeof(*wt0));
    wt0->index = 0; wt0->granularity = 1; /* Precise */

    DeckMTL4CmdSetPSO *sp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp));
    sp->pso = COMPAT_HANDLE(pso); sp->tg_width = 256; sp->tg_height = 1; sp->tg_depth = 1;
    DeckMTL4CmdSetBuffer *sb = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*sb));
    sb->stage = DECK_MTL4_SHADER_COMPUTE; sb->index = 0; sb->buffer_handle = COMPAT_HANDLE(workBuf);
    DeckMTL4CmdDispatch *dp = (DeckMTL4CmdDispatch *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*dp));
    dp->gx = elems / 256u; dp->gy = 1; dp->gz = 1;

    DeckMTL4CmdWriteTimestamp *wt1 = (DeckMTL4CmdWriteTimestamp *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_WRITE_TIMESTAMP, sizeof(*wt1));
    wt1->index = 1; wt1->granularity = 1;
    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

    DeckMTL4CmdResolveTimestamps *rt = (DeckMTL4CmdResolveTimestamps *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RESOLVE_TIMESTAMPS, sizeof(*rt));
    rt->dst_buffer = COMPAT_HANDLE(tsBuf);
    rt->dst_offset = 0;
    rt->start_index = 0;
    rt->count = 2;

    /* Immediately copy tsBuf -> copyBuf in a subsequent compute pass to verify post-resolve MTLStageBlit barrier! */
    DeckMTL4CmdBeginComputePass *cp2 = (DeckMTL4CmdBeginComputePass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp2));
    cp2->coalesce = 0;
    DeckMTL4CmdCopyB2B *b2b = (DeckMTL4CmdCopyB2B *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_BUFFER_TO_BUFFER, sizeof(*b2b));
    b2b->src_buffer = COMPAT_HANDLE(tsBuf);
    b2b->dst_buffer = COMPAT_HANDLE(copyBuf);
    b2b->size = 64;
    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

    DeckMTL4BatchReq req;
    memset(&req, 0, sizeof(req));
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE | DECK_MTL4_BATCH_FLAG_MEASURE_GPU;
    int ok = deck_mtl4_execute_batch(q, &req);
    deck_mtl4_bb_destroy(&bb);

    const uint64_t *ts = (const uint64_t *)[tsBuf contents];
    const uint64_t *cpTs = (const uint64_t *)[copyBuf contents];
    uint64_t t0 = ts[0], t1 = ts[1];
    uint64_t c0 = cpTs[0], c1 = cpTs[1];

    /* Negative control: invalid index >= DECK_MTL4_TS_HEAP_SLOTS and unaligned dst_offset */
    int neg_ok_idx = 0, neg_ok_off = 0;
    {
        DeckMTL4BatchBuilder nb;
        deck_mtl4_bb_init_heap(&nb, 512);
        DeckMTL4CmdWriteTimestamp *bad = (DeckMTL4CmdWriteTimestamp *)deck_mtl4_bb_append(&nb, DECK_MTL4_OP_WRITE_TIMESTAMP, sizeof(*bad));
        bad->index = DECK_MTL4_TS_HEAP_SLOTS;
        DeckMTL4BatchReq nr; memset(&nr, 0, sizeof(nr));
        nr.cmds_ptr = (uint64_t)(uintptr_t)nb.buf; nr.cmds_bytes = (uint64_t)nb.used;
        neg_ok_idx = (deck_mtl4_execute_batch(q, &nr) == 0 && nr.out_fallback_reason == DECK_MTL4_FB_INVALID_ARGS);
        deck_mtl4_bb_destroy(&nb);
    }
    {
        DeckMTL4BatchBuilder nb;
        deck_mtl4_bb_init_heap(&nb, 512);
        DeckMTL4CmdResolveTimestamps *bad = (DeckMTL4CmdResolveTimestamps *)deck_mtl4_bb_append(&nb, DECK_MTL4_OP_RESOLVE_TIMESTAMPS, sizeof(*bad));
        bad->dst_buffer = COMPAT_HANDLE(tsBuf); bad->dst_offset = 4; bad->start_index = 0; bad->count = 1;
        DeckMTL4BatchReq nr; memset(&nr, 0, sizeof(nr));
        nr.cmds_ptr = (uint64_t)(uintptr_t)nb.buf; nr.cmds_bytes = (uint64_t)nb.used;
        neg_ok_off = (deck_mtl4_execute_batch(q, &nr) == 0 && nr.out_fallback_reason == DECK_MTL4_FB_INVALID_ARGS);
        deck_mtl4_bb_destroy(&nb);
    }

    /* Audit regression #4a: OP_NOP + OP_RENDER_SET_BUFFER between END_COMPUTE_PASS and
     * OP_RESOLVE_TIMESTAMPS must still trigger the producer queue barrier to MTLStageBlit. */
    int lookahead_ok = 0;
    uint64_t lookahead_qbar = 0, lt0 = 0, lt1 = 0;
    {
        memset([tsBuf contents], 0, 256);
        DeckMTL4BatchBuilder lb;
        deck_mtl4_bb_init_heap(&lb, 4096);
        DeckMTL4CmdBeginComputePass *lcp = (DeckMTL4CmdBeginComputePass *)deck_mtl4_bb_append(&lb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*lcp));
        /* Deliberately 0 wait_queue_stages so ONLY END_COMPUTE_PASS lookahead can emit a queue barrier! */
        lcp->wait_queue_stages = 0;
        lcp->wait_before_stages = 0;
        DeckMTL4CmdWriteTimestamp *lwt0 = (DeckMTL4CmdWriteTimestamp *)deck_mtl4_bb_append(&lb, DECK_MTL4_OP_WRITE_TIMESTAMP, sizeof(*lwt0));
        lwt0->index = 2; lwt0->granularity = 1;
        DeckMTL4CmdSetPSO *lsp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&lb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*lsp));
        lsp->pso = COMPAT_HANDLE(pso); lsp->tg_width = 256; lsp->tg_height = 1; lsp->tg_depth = 1;
        DeckMTL4CmdSetBuffer *lsb = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&lb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*lsb));
        lsb->stage = DECK_MTL4_SHADER_COMPUTE; lsb->index = 0; lsb->buffer_handle = COMPAT_HANDLE(workBuf);
        DeckMTL4CmdDispatch *ldp = (DeckMTL4CmdDispatch *)deck_mtl4_bb_append(&lb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*ldp));
        ldp->gx = elems / 256u; ldp->gy = 1; ldp->gz = 1;
        DeckMTL4CmdWriteTimestamp *lwt1 = (DeckMTL4CmdWriteTimestamp *)deck_mtl4_bb_append(&lb, DECK_MTL4_OP_WRITE_TIMESTAMP, sizeof(*lwt1));
        lwt1->index = 3; lwt1->granularity = 1;
        deck_mtl4_bb_append(&lb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

        /* Intervening non-encoder ops between END_COMPUTE_PASS and OP_RESOLVE_TIMESTAMPS */
        deck_mtl4_bb_append(&lb, DECK_MTL4_OP_NOP, sizeof(DeckMTL4CmdHeader));
        DeckMTL4CmdSetBuffer *dummyBind = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&lb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*dummyBind));
        dummyBind->stage = DECK_MTL4_SHADER_VERTEX;
        dummyBind->index = 0;
        dummyBind->buffer_handle = COMPAT_HANDLE(workBuf);

        DeckMTL4CmdResolveTimestamps *lrt = (DeckMTL4CmdResolveTimestamps *)deck_mtl4_bb_append(&lb, DECK_MTL4_OP_RESOLVE_TIMESTAMPS, sizeof(*lrt));
        lrt->dst_buffer = COMPAT_HANDLE(tsBuf);
        lrt->dst_offset = 0;
        lrt->start_index = 2;
        lrt->count = 2;

        DeckMTL4Stats st0, st1;
        deck_mtl4_queue_get_stats(q, &st0);
        DeckMTL4BatchReq lreq;
        memset(&lreq, 0, sizeof(lreq));
        lreq.cmds_ptr = (uint64_t)(uintptr_t)lb.buf;
        lreq.cmds_bytes = (uint64_t)lb.used;
        lreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        lookahead_ok = deck_mtl4_execute_batch(q, &lreq);
        deck_mtl4_queue_get_stats(q, &st1);
        deck_mtl4_bb_destroy(&lb);
        lookahead_qbar = st1.queue_barriers - st0.queue_barriers;
        const uint64_t *lts = (const uint64_t *)[tsBuf contents];
        lt0 = lts[0]; lt1 = lts[1];
    }

    COMPAT_RELEASE(workBuf); COMPAT_RELEASE(tsBuf); COMPAT_RELEASE(copyBuf); COMPAT_RELEASE(pso);

    CHECK(ok == 1, "timestamp batch failed reason=%u op=%u", req.out_fallback_reason, req.out_unsupported_op);
    CHECK(t0 > 0u && t1 > t0, "invalid GPU timestamps t0=%llu t1=%llu", (unsigned long long)t0, (unsigned long long)t1);
    CHECK(c0 == t0 && c1 == t1, "post-resolve Blit barrier failed: copy=(%llu,%llu) vs ts=(%llu,%llu)",
          (unsigned long long)c0, (unsigned long long)c1, (unsigned long long)t0, (unsigned long long)t1);
    CHECK(neg_ok_idx && neg_ok_off, "timestamp negative bounds checks failed (%d, %d)", neg_ok_idx, neg_ok_off);
    CHECK(lookahead_ok == 1 && lookahead_qbar >= 1u && lt0 > 0u && lt1 > lt0,
          "timestamp lookahead across NOP+SET_BUFFER failed (ok=%d qbar=%llu lt0=%llu lt1=%llu)",
          lookahead_ok, (unsigned long long)lookahead_qbar, (unsigned long long)lt0, (unsigned long long)lt1);

    double ts_ms = (double)(t1 - t0) * 1e3 / (double)freq;
    double fb_ms = (req.out_gpu_end_s > req.out_gpu_start_s) ? (req.out_gpu_end_s - req.out_gpu_start_s) * 1e3 : -1.0;
    CHECK(ts_ms > 0.0 && (fb_ms < 0.0 || ts_ms <= fb_ms * 2.5 + 1.0),
          "timestamp duration mismatch: ts=%.4fms fb=%.4fms", ts_ms, fb_ms);
    printf("  [PASS] freq=%llu Hz, t0=%llu t1=%llu, ts_delta=%.4f ms vs feedback=%.4f ms (copy exact, NOP+SET_BUFFER lookahead qbar=%llu, neg checks PASS)\n",
           (unsigned long long)freq, (unsigned long long)t0, (unsigned long long)t1, ts_ms, fb_ms,
           (unsigned long long)lookahead_qbar);
    g_pass++;
    return 1;
}

#if defined(DECK_MTL4_ENABLE_WMT_TRANSLATOR)
/* ---- Test 5: Direct WMT vs Legacy BB Parity & Barrier Narrowing Suite --- */
static int test_wmt_direct_and_barrier_narrowing(id<MTLDevice> dev, DeckMTL4Queue *q) {
    printf("--- Test 5: Direct WMT Parity + Barrier Narrowing & Anti-Aliasing Falsification ---\n");

    /* 5a: Direct vs Legacy parity with >256KB SetBytes scratch grow + op 61 prepare/commit + unsupported op */
    {
        NSString *src =
            @"#include <metal_stdlib>\n"
            @"using namespace metal;\n"
            @"kernel void sum_bytes(device const uint *inInline [[buffer(0)]],\n"
            @"                      device uint *outBuf [[buffer(1)]],\n"
            @"                      uint tid [[thread_position_in_grid]]) {\n"
            @"    if (tid == 0) {\n"
            @"        uint acc = 0;\n"
            @"        for (uint i = 0; i < 64u; i++) acc += inInline[i];\n"
            @"        outBuf[0] ^= acc;\n"
            @"    }\n"
            @"}\n";
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
        id<MTLFunction> fn = [lib newFunctionWithName:@"sum_bytes"];
        id<MTLComputePipelineState> cpso = [dev newComputePipelineStateWithFunction:fn error:&err];
        COMPAT_RELEASE(fn); COMPAT_RELEASE(lib);
        CHECK(cpso != nil, "sum_bytes PSO failed");

        /* 100 x 3072B = 307,200B (> 256KB default scratch) triggers automatic scratch grow & retry! */
        const uint32_t chunks = 100u;
        const uint32_t chunk_bytes = 3072u;
        uint32_t *payload = (uint32_t *)malloc(chunk_bytes);
        uint32_t expected_xor = 0;
        for (uint32_t j = 0; j < chunk_bytes / 4u; j++) payload[j] = 0x100u + j;
        uint32_t single_sum = 0;
        for (uint32_t j = 0; j < 64u; j++) single_sum += payload[j];
        /* Note: running 100 dispatches with force_serial=1 XORs single_sum 100 times, OR let's run 99 times! */
        const uint32_t n_ops = 99u;
        for (uint32_t k = 0; k < n_ops; k++) expected_xor ^= single_sum;
        (void)chunks;

        struct wmtcmd_compute_setpso cpso_cmd = {0};
        struct wmtcmd_compute_setbuffer cbuf_cmd = {0};
        struct wmtcmd_compute_setbytes *sb_cmds = (struct wmtcmd_compute_setbytes *)calloc(n_ops, sizeof(*sb_cmds));
        struct wmtcmd_compute_dispatch *dp_cmds = (struct wmtcmd_compute_dispatch *)calloc(n_ops, sizeof(*dp_cmds));
        id<MTLBuffer> outDirect = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
        id<MTLBuffer> outLegacy = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
        id<MTLBuffer> outPrep   = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];

        deck_mtl4_set_serial_dispatch(1);
        for (int run = 0; run < 3; run++) {
            id<MTLBuffer> outB = (run == 0) ? outLegacy : ((run == 1) ? outDirect : outPrep);
            memset([outB contents], 0, 64);
            deck_mtl4_set_wmt_direct(run == 0 ? 0 : 1);

            cpso_cmd.type = WMTComputeCommandSetPSO; cpso_cmd.pso = COMPAT_HANDLE(cpso);
            cpso_cmd.threadgroup_size = (struct WMTSize){1,1,1}; cpso_cmd.next.ptr = &cbuf_cmd;
            cbuf_cmd.type = WMTComputeCommandSetBuffer; cbuf_cmd.index = 1; cbuf_cmd.buffer = COMPAT_HANDLE(outB);
            cbuf_cmd.next.ptr = &sb_cmds[0];
            for (uint32_t k = 0; k < n_ops; k++) {
                sb_cmds[k].type = WMTComputeCommandSetBytes;
                sb_cmds[k].index = 0;
                sb_cmds[k].bytes.ptr = payload;
                sb_cmds[k].length = chunk_bytes;
                sb_cmds[k].next.ptr = &dp_cmds[k];
                dp_cmds[k].type = WMTComputeCommandDispatch;
                dp_cmds[k].size = (struct WMTSize){1,1,1};
                dp_cmds[k].next.ptr = (k + 1u < n_ops) ? (void *)&sb_cmds[k + 1u] : NULL;
            }
            DeckMTL4WmtSegment seg = {0};
            seg.kind = DECK_MTL4_WMT_SEG_COMPUTE;
            seg.cmd_head_ptr = (uint64_t)(uintptr_t)&cpso_cmd;
            DeckMTL4WmtBatchReq wreq = {0};
            wreq.segments_ptr = (uint64_t)(uintptr_t)&seg;
            wreq.segment_count = 1;
            wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;

            if (run < 2) {
                int ok = deck_mtl4_execute_wmt_batch(q, &wreq);
                CHECK(ok == 1, "5a run=%d scratch-grow failed reason=%u", run, wreq.out_fallback_reason);
            } else {
                uint32_t tok = deck_mtl4_prepare_wmt_batch(q, &wreq);
                CHECK(tok != 0u, "5a direct prepare scratch-grow failed reason=%u", wreq.out_fallback_reason);
                DeckMTL4CommitPreparedReq creq = {0};
                creq.prepared_token = tok;
                int cok = deck_mtl4_commit_prepared_ex(q, &creq);
                CHECK(cok == 1, "5a direct commit_prepared failed");
                CHECK(deck_mtl4_queue_wait_idle(q, 5000) == 1, "5a wait_idle failed");
            }
        }
        uint32_t vLeg = *(uint32_t *)[outLegacy contents];
        uint32_t vDir = *(uint32_t *)[outDirect contents];
        uint32_t vPrp = *(uint32_t *)[outPrep contents];
        free(payload); free(sb_cmds); free(dp_cmds);
        COMPAT_RELEASE(outDirect); COMPAT_RELEASE(outLegacy); COMPAT_RELEASE(outPrep); COMPAT_RELEASE(cpso);
        deck_mtl4_set_serial_dispatch(-1);
        CHECK(vLeg == expected_xor && vDir == expected_xor && vPrp == expected_xor,
              "5a scratch-grow mismatch: exp=0x%x leg=0x%x dir=0x%x prep=0x%x", expected_xor, vLeg, vDir, vPrp);

        /* Unsupported op clean fallback on direct path (execute & prepare) */
        deck_mtl4_set_wmt_direct(1);
        struct wmtcmd_base badCmd = {0};
        badCmd.type = 0xBEEFu;
        DeckMTL4WmtSegment badSeg = {0};
        badSeg.kind = DECK_MTL4_WMT_SEG_COMPUTE;
        badSeg.cmd_head_ptr = (uint64_t)(uintptr_t)&badCmd;
        DeckMTL4WmtBatchReq badReq = {0};
        badReq.segments_ptr = (uint64_t)(uintptr_t)&badSeg;
        badReq.segment_count = 1;
        CHECK(deck_mtl4_execute_wmt_batch(q, &badReq) == 0 &&
              badReq.out_fallback_reason == DECK_MTL4_FB_UNSUPPORTED_OP &&
              badReq.out_unsupported_op == 0xBEEFu,
              "5a direct unsupported op execute fallback mismatch (reason=%u op=%u)",
              badReq.out_fallback_reason, badReq.out_unsupported_op);
        CHECK(deck_mtl4_prepare_wmt_batch(q, &badReq) == 0 &&
              badReq.out_fallback_reason == DECK_MTL4_FB_UNSUPPORTED_OP,
              "5a direct unsupported op prepare fallback mismatch");

        /* Audit regression #3: SetBytes oversize (>16MB + >4GB 64->32 wrap) & NULL-ptr guards
         * under BOTH WMT_DIRECT=1 and WMT_DIRECT=0 for both Compute and Fragment SetBytes. */
        MTLTextureDescriptor *sbTd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                        width:16 height:16 mipmapped:NO];
        sbTd.usage = MTLTextureUsageRenderTarget;
        sbTd.storageMode = MTLStorageModePrivate;
        id<MTLTexture> sbRt = [dev newTextureWithDescriptor:sbTd];
        struct WMTRenderPassInfo sbRpi = {0};
        sbRpi.colors[0].texture = COMPAT_HANDLE(sbRt);
        sbRpi.colors[0].load_action = (enum WMTLoadAction)MTLLoadActionClear;
        sbRpi.colors[0].store_action = (enum WMTStoreAction)MTLStoreActionStore;
        uint8_t dummyBytes[64] = {0};
        const uint64_t wrap_len = (1ull << 32) + 64ull;
        const uint64_t over_len = (uint64_t)DECK_MTL4_SCRATCH_MAX + 64ull;

        for (int mode = 0; mode <= 1; mode++) {
            deck_mtl4_set_wmt_direct(mode);
            /* Compute SetBytes: NULL ptr, 64->32 wrap, >16MB */
            const uint64_t c_lens[3] = { 64ull, wrap_len, over_len };
            const void *c_ptrs[3] = { NULL, dummyBytes, dummyBytes };
            const uint32_t c_exp[3] = { DECK_MTL4_FB_INVALID_ARGS, DECK_MTL4_FB_SCRATCH_OVERFLOW, DECK_MTL4_FB_SCRATCH_OVERFLOW };
            for (int tc = 0; tc < 3; tc++) {
                struct wmtcmd_compute_setbytes csb = {0};
                csb.type = WMTComputeCommandSetBytes;
                csb.index = 0;
                csb.bytes.ptr = (void *)c_ptrs[tc];
                csb.length = c_lens[tc];
                DeckMTL4WmtSegment s = {0};
                s.kind = DECK_MTL4_WMT_SEG_COMPUTE;
                s.cmd_head_ptr = (uint64_t)(uintptr_t)&csb;
                DeckMTL4WmtBatchReq wr = {0};
                wr.segments_ptr = (uint64_t)(uintptr_t)&s;
                wr.segment_count = 1;
                int ok_e = deck_mtl4_execute_wmt_batch(q, &wr);
                CHECK(ok_e == 0 && wr.out_fallback_reason == c_exp[tc],
                      "5a SetBytes compute mode=%d tc=%d expected fail=%u got ok=%d reason=%u",
                      mode, tc, c_exp[tc], ok_e, wr.out_fallback_reason);
                if (mode == 1) {
                    DeckMTL4WmtBatchReq pr = {0};
                    pr.segments_ptr = (uint64_t)(uintptr_t)&s;
                    pr.segment_count = 1;
                    uint32_t tok = deck_mtl4_prepare_wmt_batch(q, &pr);
                    CHECK(tok == 0u && pr.out_fallback_reason == c_exp[tc],
                          "5a SetBytes compute prepare tc=%d expected fail=%u got tok=%u reason=%u",
                          tc, c_exp[tc], tok, pr.out_fallback_reason);
                }
            }
            /* Render Fragment SetBytes: NULL ptr, 64->32 wrap, >16MB */
            for (int tc = 0; tc < 3; tc++) {
                struct wmtcmd_render_setbytes rsb = {0};
                rsb.type = WMTRenderCommandSetFragmentBytes;
                rsb.index = 0;
                rsb.bytes.ptr = (void *)c_ptrs[tc];
                rsb.length = c_lens[tc];
                DeckMTL4WmtSegment s = {0};
                s.kind = DECK_MTL4_WMT_SEG_RENDER;
                s.render_pass_ptr = (uint64_t)(uintptr_t)&sbRpi;
                s.cmd_head_ptr = (uint64_t)(uintptr_t)&rsb;
                DeckMTL4WmtBatchReq wr = {0};
                wr.segments_ptr = (uint64_t)(uintptr_t)&s;
                wr.segment_count = 1;
                int ok_e = deck_mtl4_execute_wmt_batch(q, &wr);
                CHECK(ok_e == 0 && wr.out_fallback_reason == c_exp[tc],
                      "5a SetBytes render mode=%d tc=%d expected fail=%u got ok=%d reason=%u",
                      mode, tc, c_exp[tc], ok_e, wr.out_fallback_reason);
            }
        }
        COMPAT_RELEASE(sbRt);
        printf("  [PASS] 5a SetBytes NULL/64->32-wrap/>16MB negative checks: 15/15 clean rejects (direct & legacy)\n");
    }

    /* 5b: Disjoint 8-buffer blit burst (BARRIER_NARROW=1 vs 0) + Same-buffer RAW */
    {
        const uint32_t NB = 8u;
        const size_t BSZ = 16384u;
        id<MTLBuffer> srcB[8], dstB[8];
        for (uint32_t i = 0; i < NB; i++) {
            srcB[i] = [dev newBufferWithLength:BSZ options:MTLResourceStorageModeShared];
            dstB[i] = [dev newBufferWithLength:BSZ options:MTLResourceStorageModeShared];
        }
        uint64_t barriers_off = 0, barriers_on = 0;
        for (int narrow = 0; narrow <= 1; narrow++) {
            deck_mtl4_set_wmt_direct(1);
            deck_mtl4_set_barrier_narrow(narrow);
            for (uint32_t i = 0; i < NB; i++) {
                memset([srcB[i] contents], 0, BSZ);
                memset([dstB[i] contents], 0, BSZ);
            }
            struct wmtcmd_blit_fillbuffer fills[8];
            struct wmtcmd_blit_copy_from_buffer_to_buffer copies[8];
            memset(fills, 0, sizeof(fills));
            memset(copies, 0, sizeof(copies));
            for (uint32_t i = 0; i < NB; i++) {
                fills[i].type = WMTBlitCommandFillBuffer;
                fills[i].buffer = COMPAT_HANDLE(srcB[i]);
                fills[i].offset = 0; fills[i].length = BSZ;
                fills[i].value = (uint8_t)(0x30u + i);
                fills[i].next.ptr = (i + 1u < NB) ? (void *)&fills[i + 1u] : (void *)&copies[0];
                copies[i].type = WMTBlitCommandCopyFromBufferToBuffer;
                copies[i].src = COMPAT_HANDLE(srcB[i]); copies[i].src_offset = 0;
                copies[i].dst = COMPAT_HANDLE(dstB[i]); copies[i].dst_offset = 0;
                copies[i].copy_length = BSZ;
                copies[i].next.ptr = (i + 1u < NB) ? (void *)&copies[i + 1u] : NULL;
            }
            DeckMTL4WmtSegment seg = {0};
            seg.kind = DECK_MTL4_WMT_SEG_BLIT;
            seg.cmd_head_ptr = (uint64_t)(uintptr_t)&fills[0];
            DeckMTL4Stats st0, st1;
            deck_mtl4_queue_get_stats(q, &st0);
            DeckMTL4WmtBatchReq wreq = {0};
            wreq.segments_ptr = (uint64_t)(uintptr_t)&seg;
            wreq.segment_count = 1;
            wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            int ok = deck_mtl4_execute_wmt_batch(q, &wreq);
            deck_mtl4_queue_get_stats(q, &st1);
            CHECK(ok == 1, "5b blit burst narrow=%d failed", narrow);
            uint64_t db = st1.intra_encoder_barriers - st0.intra_encoder_barriers;
            if (narrow == 0) barriers_off = db; else barriers_on = db;
            for (uint32_t i = 0; i < NB; i++) {
                const uint8_t *p = (const uint8_t *)[dstB[i] contents];
                uint8_t exp = (uint8_t)(0x30u + i);
                for (size_t k = 0; k < BSZ; k++) {
                    CHECK(p[k] == exp, "5b narrow=%d buf=%u byte=%zu got=0x%02x exp=0x%02x", narrow, i, k, p[k], exp);
                }
            }
        }
        /* Same-buffer RAW chain: Fill(A) -> Copy(A->B) -> Copy(B->C) x32 under narrow=1 */
        deck_mtl4_set_barrier_narrow(1);
        for (uint32_t it = 0; it < 32u; it++) {
            uint8_t pat = (uint8_t)(0x50u + it);
            memset([dstB[0] contents], 0, BSZ);
            memset([dstB[1] contents], 0, BSZ);
            struct wmtcmd_blit_fillbuffer f0 = {0};
            struct wmtcmd_blit_copy_from_buffer_to_buffer c0 = {0}, c1 = {0};
            f0.type = WMTBlitCommandFillBuffer; f0.buffer = COMPAT_HANDLE(srcB[0]); f0.length = BSZ; f0.value = pat; f0.next.ptr = &c0;
            c0.type = WMTBlitCommandCopyFromBufferToBuffer; c0.src = COMPAT_HANDLE(srcB[0]); c0.dst = COMPAT_HANDLE(dstB[0]); c0.copy_length = BSZ; c0.next.ptr = &c1;
            c1.type = WMTBlitCommandCopyFromBufferToBuffer; c1.src = COMPAT_HANDLE(dstB[0]); c1.dst = COMPAT_HANDLE(dstB[1]); c1.copy_length = BSZ; c1.next.ptr = NULL;
            DeckMTL4WmtSegment seg = {0};
            seg.kind = DECK_MTL4_WMT_SEG_BLIT;
            seg.cmd_head_ptr = (uint64_t)(uintptr_t)&f0;
            DeckMTL4WmtBatchReq wreq = {0};
            wreq.segments_ptr = (uint64_t)(uintptr_t)&seg; wreq.segment_count = 1;
            wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            CHECK(deck_mtl4_execute_wmt_batch(q, &wreq) == 1, "5b RAW iter %u failed", it);
            const uint8_t *p = (const uint8_t *)[dstB[1] contents];
            CHECK(p[0] == pat && p[BSZ - 1] == pat, "5b RAW stale read iter=%u got=(0x%02x,0x%02x) exp=0x%02x", it, p[0], p[BSZ - 1], pat);
        }
        for (uint32_t i = 0; i < NB; i++) { COMPAT_RELEASE(srcB[i]); COMPAT_RELEASE(dstB[i]); }
        CHECK(barriers_on < barriers_off && barriers_on == 1u && barriers_off == 15u,
              "5b expected narrowed barriers=1 vs conservative=15, got narrow=%llu off=%llu",
              (unsigned long long)barriers_on, (unsigned long long)barriers_off);
        printf("  [PASS] 5b disjoint 8-buf blit burst: intra barriers %llu (narrow=1) vs %llu (narrow=0), RAW 32/32 exact\n",
               (unsigned long long)barriers_on, (unsigned long long)barriers_off);
    }

    /* 5c: ANTI-ALIASING FALSIFICATION #1 — Two distinct MTLBuffers placed at offset 0 on same MTLHeap */
    {
        const size_t HSZ = 65536u;
        MTLHeapDescriptor *hd = [[MTLHeapDescriptor alloc] init];
        hd.type = MTLHeapTypePlacement;
        hd.size = 256u * 1024u;
        hd.storageMode = MTLStorageModeShared;
        hd.hazardTrackingMode = MTLHazardTrackingModeUntracked;
        id<MTLHeap> heap = [dev newHeapWithDescriptor:hd];
        COMPAT_RELEASE(hd);
        CHECK(heap != nil, "5c placement MTLHeap creation failed");

        id<MTLBuffer> hbufA = [heap newBufferWithLength:HSZ options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked offset:0];
        id<MTLBuffer> hbufB = [heap newBufferWithLength:HSZ options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked offset:0];
        id<MTLBuffer> readB = [dev newBufferWithLength:HSZ options:MTLResourceStorageModeShared];
        CHECK(hbufA != nil && hbufB != nil && hbufA != hbufB, "5c aliased heap buffers setup failed");
        CHECK([hbufA heap] != nil && [hbufB heap] != nil, "5c heap buffers missing heap ref");

        deck_mtl4_set_wmt_direct(1);
        deck_mtl4_set_barrier_narrow(1);
        uint64_t total_alias_barriers = 0;
        for (uint32_t it = 0; it < 64u; it++) {
            uint8_t pat = (uint8_t)(0xA0u + (it & 0x3Fu));
            memset([hbufA contents], 0, HSZ);
            memset([readB contents], 0, HSZ);
            struct wmtcmd_blit_fillbuffer f0 = {0};
            struct wmtcmd_blit_copy_from_buffer_to_buffer c0 = {0};
            f0.type = WMTBlitCommandFillBuffer; f0.buffer = COMPAT_HANDLE(hbufA); f0.length = HSZ; f0.value = pat; f0.next.ptr = &c0;
            c0.type = WMTBlitCommandCopyFromBufferToBuffer; c0.src = COMPAT_HANDLE(hbufB); c0.dst = COMPAT_HANDLE(readB); c0.copy_length = HSZ; c0.next.ptr = NULL;
            DeckMTL4WmtSegment seg = {0};
            seg.kind = DECK_MTL4_WMT_SEG_BLIT;
            seg.cmd_head_ptr = (uint64_t)(uintptr_t)&f0;
            DeckMTL4Stats st0, st1;
            deck_mtl4_queue_get_stats(q, &st0);
            DeckMTL4WmtBatchReq wreq = {0};
            wreq.segments_ptr = (uint64_t)(uintptr_t)&seg; wreq.segment_count = 1;
            wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            CHECK(deck_mtl4_execute_wmt_batch(q, &wreq) == 1, "5c heap-alias iter %u failed", it);
            deck_mtl4_queue_get_stats(q, &st1);
            total_alias_barriers += (st1.intra_encoder_barriers - st0.intra_encoder_barriers);
            const uint8_t *p = (const uint8_t *)[readB contents];
            for (size_t k = 0; k < HSZ; k += 257u) {
                CHECK(p[k] == pat, "5c heap-alias stale read iter=%u off=%zu got=0x%02x exp=0x%02x", it, k, p[k], pat);
            }
            CHECK(p[HSZ - 1] == pat, "5c heap-alias tail stale read iter=%u", it);
        }
        COMPAT_RELEASE(hbufA); COMPAT_RELEASE(hbufB); COMPAT_RELEASE(readB); COMPAT_RELEASE(heap);
        CHECK(total_alias_barriers == 64u, "5c expected 64 conservative barriers for heap-aliased handles, got %llu",
              (unsigned long long)total_alias_barriers);
        printf("  [PASS] 5c anti-aliasing heap-placed distinct handles: 64/64 barriers emitted, 0 stale reads\n");
    }

    /* 5d: ANTI-ALIASING FALSIFICATION #2 — Texture View <-> Base Texture (both directions, tests bt.has_aliased poison!) */
    {
        const uint32_t TW = 64u, TH = 64u;
        const size_t TBYTES = (size_t)TW * TH * 4u;
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                      width:TW height:TH mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> baseTex = [dev newTextureWithDescriptor:td];
        id<MTLTexture> viewTex = [baseTex newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm];
        id<MTLBuffer> srcBuf   = [dev newBufferWithLength:TBYTES options:MTLResourceStorageModeShared];
        id<MTLBuffer> dstBuf   = [dev newBufferWithLength:TBYTES options:MTLResourceStorageModeShared];
        CHECK(baseTex != nil && viewTex != nil && [viewTex parentTexture] == baseTex, "5d tex view setup failed");

        deck_mtl4_set_wmt_direct(1);
        deck_mtl4_set_barrier_narrow(1);
        uint64_t view_barriers = 0;
        for (int dir = 0; dir < 2; dir++) {
            uint8_t pat = (dir == 0) ? 0x6Bu : 0x9Du;
            memset([srcBuf contents], pat, TBYTES);
            memset([dstBuf contents], 0, TBYTES);
            struct wmtcmd_blit_copy_from_buffer_to_texture b2t = {0};
            struct wmtcmd_blit_copy_from_texture_to_buffer t2b = {0};
            b2t.type = WMTBlitCommandCopyFromBufferToTexture;
            b2t.src = COMPAT_HANDLE(srcBuf);
            b2t.bytes_per_row = TW * 4u; b2t.bytes_per_image = (uint32_t)TBYTES;
            b2t.size = (struct WMTSize){TW, TH, 1};
            b2t.dst = (dir == 0) ? COMPAT_HANDLE(viewTex) : COMPAT_HANDLE(baseTex);
            b2t.next.ptr = &t2b;
            t2b.type = WMTBlitCommandCopyFromTextureToBuffer;
            t2b.src = (dir == 0) ? COMPAT_HANDLE(baseTex) : COMPAT_HANDLE(viewTex);
            t2b.size = (struct WMTSize){TW, TH, 1};
            t2b.dst = COMPAT_HANDLE(dstBuf);
            t2b.bytes_per_row = TW * 4u; t2b.bytes_per_image = (uint32_t)TBYTES;
            t2b.next.ptr = NULL;
            DeckMTL4WmtSegment seg = {0};
            seg.kind = DECK_MTL4_WMT_SEG_BLIT;
            seg.cmd_head_ptr = (uint64_t)(uintptr_t)&b2t;
            DeckMTL4Stats st0, st1;
            deck_mtl4_queue_get_stats(q, &st0);
            DeckMTL4WmtBatchReq wreq = {0};
            wreq.segments_ptr = (uint64_t)(uintptr_t)&seg; wreq.segment_count = 1;
            wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            CHECK(deck_mtl4_execute_wmt_batch(q, &wreq) == 1, "5d tex-view dir=%d failed", dir);
            deck_mtl4_queue_get_stats(q, &st1);
            view_barriers += (st1.intra_encoder_barriers - st0.intra_encoder_barriers);
            const uint8_t *p = (const uint8_t *)[dstBuf contents];
            CHECK(p[0] == pat && p[TBYTES - 1] == pat, "5d tex-view dir=%d stale read", dir);
        }
        COMPAT_RELEASE(viewTex); COMPAT_RELEASE(baseTex); COMPAT_RELEASE(srcBuf); COMPAT_RELEASE(dstBuf);
        CHECK(view_barriers == 2u, "5d expected 2 conservative barriers for tex-view/base RAW, got %llu",
              (unsigned long long)view_barriers);
        printf("  [PASS] 5d anti-aliasing texture view <-> base texture: 2/2 barriers emitted, 0 stale reads\n");
    }

    /* 5e: deferred_explicit_barrier across empty BLIT segment under Direct WMT + force_serial=0 */
    {
        NSString *src =
            @"#include <metal_stdlib>\n"
            @"using namespace metal;\n"
            @"kernel void write_val(device uint *b [[buffer(0)]], constant uint &v [[buffer(1)]], uint tid [[thread_position_in_grid]]) {\n"
            @"    b[tid] = v + tid;\n"
            @"}\n"
            @"kernel void copy_val(device const uint *src [[buffer(0)]], device uint *dst [[buffer(1)]], uint tid [[thread_position_in_grid]]) {\n"
            @"    dst[tid] = src[tid] ^ 0x55AA55AAu;\n"
            @"}\n";
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
        id<MTLFunction> fw = [lib newFunctionWithName:@"write_val"];
        id<MTLFunction> fc = [lib newFunctionWithName:@"copy_val"];
        id<MTLComputePipelineState> psoW = [dev newComputePipelineStateWithFunction:fw error:&err];
        id<MTLComputePipelineState> psoC = [dev newComputePipelineStateWithFunction:fc error:&err];
        COMPAT_RELEASE(fw); COMPAT_RELEASE(fc); COMPAT_RELEASE(lib);
        CHECK(psoW && psoC, "5e PSOs failed");

        const uint32_t CNT = 16384u;
        id<MTLBuffer> bufA = [dev newBufferWithLength:CNT * 4u options:MTLResourceStorageModeShared];
        id<MTLBuffer> bufB = [dev newBufferWithLength:CNT * 4u options:MTLResourceStorageModeShared];
        deck_mtl4_set_wmt_direct(1);
        deck_mtl4_set_serial_dispatch(0);
        deck_mtl4_set_barrier_narrow(1);

        for (uint32_t it = 0; it < 32u; it++) {
            uint32_t val = 0x10000u * (it + 1u);
            memset([bufA contents], 0, CNT * 4u);
            memset([bufB contents], 0, CNT * 4u);
            struct wmtcmd_compute_setpso cw0 = {0}; struct wmtcmd_compute_setbuffer cw1 = {0};
            struct wmtcmd_compute_setbytes cw2 = {0}; struct wmtcmd_compute_dispatch cw3 = {0};
            cw0.type = WMTComputeCommandSetPSO; cw0.pso = COMPAT_HANDLE(psoW); cw0.threadgroup_size = (struct WMTSize){64,1,1}; cw0.next.ptr = &cw1;
            cw1.type = WMTComputeCommandSetBuffer; cw1.index = 0; cw1.buffer = COMPAT_HANDLE(bufA); cw1.next.ptr = &cw2;
            cw2.type = WMTComputeCommandSetBytes; cw2.index = 1; cw2.bytes.ptr = &val; cw2.length = 4; cw2.next.ptr = &cw3;
            cw3.type = WMTComputeCommandDispatch; cw3.size = (struct WMTSize){CNT / 64u, 1, 1}; cw3.next.ptr = NULL;

            struct wmtcmd_base emptyBlit = {0}; emptyBlit.type = WMTBlitCommandNop;

            struct wmtcmd_compute_setpso cc0 = {0}; struct wmtcmd_compute_setbuffer cc1 = {0}, cc2 = {0};
            struct wmtcmd_compute_dispatch cc3 = {0};
            cc0.type = WMTComputeCommandSetPSO; cc0.pso = COMPAT_HANDLE(psoC); cc0.threadgroup_size = (struct WMTSize){64,1,1}; cc0.next.ptr = &cc1;
            cc1.type = WMTComputeCommandSetBuffer; cc1.index = 0; cc1.buffer = COMPAT_HANDLE(bufA); cc1.next.ptr = &cc2;
            cc2.type = WMTComputeCommandSetBuffer; cc2.index = 1; cc2.buffer = COMPAT_HANDLE(bufB); cc2.next.ptr = &cc3;
            cc3.type = WMTComputeCommandDispatch; cc3.size = (struct WMTSize){CNT / 64u, 1, 1}; cc3.next.ptr = NULL;

            DeckMTL4WmtSegment segs[3];
            memset(segs, 0, sizeof(segs));
            segs[0].kind = DECK_MTL4_WMT_SEG_COMPUTE; segs[0].cmd_head_ptr = (uint64_t)(uintptr_t)&cw0;
            segs[1].kind = DECK_MTL4_WMT_SEG_BLIT;    segs[1].cmd_head_ptr = (uint64_t)(uintptr_t)&emptyBlit; segs[1].flags = 1u; /* explicit barrier on empty seg! */
            segs[2].kind = DECK_MTL4_WMT_SEG_COMPUTE; segs[2].cmd_head_ptr = (uint64_t)(uintptr_t)&cc0;

            DeckMTL4WmtBatchReq wreq = {0};
            wreq.segments_ptr = (uint64_t)(uintptr_t)segs; wreq.segment_count = 3;
            wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            CHECK(deck_mtl4_execute_wmt_batch(q, &wreq) == 1, "5e deferred barrier iter %u failed", it);
            const uint32_t *out = (const uint32_t *)[bufB contents];
            CHECK(out[0] == (val ^ 0x55AA55AAu) && out[CNT - 1] == ((val + CNT - 1u) ^ 0x55AA55AAu),
                  "5e deferred barrier stale read iter=%u", it);
        }
        COMPAT_RELEASE(bufA); COMPAT_RELEASE(bufB); COMPAT_RELEASE(psoW); COMPAT_RELEASE(psoC);
        deck_mtl4_set_serial_dispatch(-1);
        printf("  [PASS] 5e Direct WMT deferred_explicit_barrier across empty BLIT: 32/32 exact\n");
    }

    /* 5f: ANTI-ALIASING FALSIFICATION #3 (Buffer-Backed Linear Texture) + Inter-Batch Narrowing (Render -> Compute -> Render) */
    {
        const uint32_t LW = 64u, LH = 64u;
        const size_t ROW = (size_t)LW * 4u;
        const size_t LBYTES = ROW * LH;
        id<MTLBuffer> backingBuf = [dev newBufferWithLength:LBYTES options:MTLResourceStorageModeShared];
        MTLTextureDescriptor *ltd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                       width:LW height:LH mipmapped:NO];
        ltd.storageMode = MTLStorageModeShared;
        ltd.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> linTex = [backingBuf newTextureWithDescriptor:ltd offset:0 bytesPerRow:ROW];
        id<MTLBuffer> readB = [dev newBufferWithLength:LBYTES options:MTLResourceStorageModeShared];
        CHECK(linTex != nil && [linTex buffer] == backingBuf, "5f linear buffer-backed texture setup failed");

        deck_mtl4_set_wmt_direct(1);
        deck_mtl4_set_barrier_narrow(1);
        memset([backingBuf contents], 0, LBYTES);
        memset([readB contents], 0, LBYTES);
        struct wmtcmd_blit_fillbuffer f0 = {0};
        struct wmtcmd_blit_copy_from_texture_to_buffer t2b = {0};
        f0.type = WMTBlitCommandFillBuffer; f0.buffer = COMPAT_HANDLE(backingBuf); f0.length = LBYTES; f0.value = 0xE7u; f0.next.ptr = &t2b;
        t2b.type = WMTBlitCommandCopyFromTextureToBuffer;
        t2b.src = COMPAT_HANDLE(linTex); t2b.size = (struct WMTSize){LW, LH, 1};
        t2b.dst = COMPAT_HANDLE(readB); t2b.bytes_per_row = (uint32_t)ROW; t2b.bytes_per_image = (uint32_t)LBYTES;
        DeckMTL4WmtSegment seg = {0};
        seg.kind = DECK_MTL4_WMT_SEG_BLIT; seg.cmd_head_ptr = (uint64_t)(uintptr_t)&f0;
        DeckMTL4Stats st0, st1;
        deck_mtl4_queue_get_stats(q, &st0);
        DeckMTL4WmtBatchReq wreq = {0};
        wreq.segments_ptr = (uint64_t)(uintptr_t)&seg; wreq.segment_count = 1;
        wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        CHECK(deck_mtl4_execute_wmt_batch(q, &wreq) == 1, "5f buffer-backed tex RAW failed");
        deck_mtl4_queue_get_stats(q, &st1);
        const uint8_t *rp = (const uint8_t *)[readB contents];
        CHECK(st1.intra_encoder_barriers - st0.intra_encoder_barriers >= 1u,
              "5f expected barrier for buffer-backed texture aliasing");
        CHECK(rp[0] == 0xE7u && rp[LBYTES - 1] == 0xE7u, "5f buffer-backed texture stale read");
        COMPAT_RELEASE(linTex); COMPAT_RELEASE(backingBuf); COMPAT_RELEASE(readB);

        /* Inter-batch Render -> Compute -> Render stage narrowing (32 back-to-back iterations without wait between batches) */
        NSString *ibSrc =
            @"#include <metal_stdlib>\n"
            @"using namespace metal;\n"
            @"struct VOut { float4 pos [[position]]; };\n"
            @"vertex VOut vs_fs(uint vid [[vertex_id]]) {\n"
            @"    float2 p[3] = { float2(-1,-1), float2(3,-1), float2(-1,3) };\n"
            @"    VOut o; o.pos = float4(p[vid], 0, 1); return o;\n"
            @"}\n"
            @"fragment float4 fs_const(constant float4 &c [[buffer(0)]]) { return c; }\n"
            @"kernel void tex_to_buf(texture2d<float, access::read> t [[texture(0)]],\n"
            @"                       device float4 *out [[buffer(0)]],\n"
            @"                       uint tid [[thread_position_in_grid]]) {\n"
            @"    if (tid == 0) out[0] = t.read(uint2(16, 16)) * 0.5f;\n"
            @"}\n";
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:ibSrc options:nil error:&err];
        id<MTLFunction> fv = [lib newFunctionWithName:@"vs_fs"];
        id<MTLFunction> ff = [lib newFunctionWithName:@"fs_const"];
        id<MTLFunction> fk = [lib newFunctionWithName:@"tex_to_buf"];
        MTLRenderPipelineDescriptor *rpd0 = [[MTLRenderPipelineDescriptor alloc] init];
        rpd0.vertexFunction = fv; rpd0.fragmentFunction = ff;
        rpd0.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
        id<MTLRenderPipelineState> rpso0 = [dev newRenderPipelineStateWithDescriptor:rpd0 error:&err];
        id<MTLComputePipelineState> cpso0 = [dev newComputePipelineStateWithFunction:fk error:&err];
        COMPAT_RELEASE(rpd0); COMPAT_RELEASE(fv); COMPAT_RELEASE(ff); COMPAT_RELEASE(fk); COMPAT_RELEASE(lib);
        CHECK(rpso0 && cpso0, "5f inter-batch PSOs failed");

        MTLTextureDescriptor *ftd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
                                                                                       width:32 height:32 mipmapped:NO];
        ftd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        ftd.storageMode = MTLStorageModePrivate;
        id<MTLTexture> rtA = [dev newTextureWithDescriptor:ftd];
        id<MTLTexture> rtB = [dev newTextureWithDescriptor:ftd];
        id<MTLBuffer> midBuf = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
        id<MTLBuffer> finalBuf = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];

        for (uint32_t it = 0; it < 32u; it++) {
            float col[4] = { (float)(it + 1u) * 0.1f, 0.4f, 0.8f, 1.0f };
            /* Batch 1: Render writes rtA (end_stages = STAGE_FRAGMENT) */
            struct WMTRenderPassInfo rpiA = {0};
            rpiA.colors[0].texture = COMPAT_HANDLE(rtA);
            rpiA.colors[0].load_action = (enum WMTLoadAction)MTLLoadActionClear;
            rpiA.colors[0].store_action = (enum WMTStoreAction)MTLStoreActionStore;
            struct wmtcmd_render_setpso rs0 = {0}; struct wmtcmd_render_setbytes rs1 = {0}; struct wmtcmd_render_draw rs2 = {0};
            rs0.type = WMTRenderCommandSetPSO; rs0.pso = COMPAT_HANDLE(rpso0); rs0.next.ptr = &rs1;
            rs1.type = WMTRenderCommandSetFragmentBytes; rs1.index = 0; rs1.bytes.ptr = col; rs1.length = sizeof(col); rs1.next.ptr = &rs2;
            rs2.type = WMTRenderCommandDraw; rs2.primitive_type = (enum WMTPrimitiveType)MTLPrimitiveTypeTriangle; rs2.vertex_count = 3; rs2.instance_count = 1;
            DeckMTL4WmtSegment s1 = {0}; s1.kind = DECK_MTL4_WMT_SEG_RENDER; s1.render_pass_ptr = (uint64_t)(uintptr_t)&rpiA; s1.cmd_head_ptr = (uint64_t)(uintptr_t)&rs0;
            DeckMTL4WmtBatchReq w1 = {0}; w1.segments_ptr = (uint64_t)(uintptr_t)&s1; w1.segment_count = 1; w1.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY;
            CHECK(deck_mtl4_execute_wmt_batch(q, &w1) == 1, "5f inter-batch B1 iter=%u", it);

            /* Batch 2: Compute reads rtA -> writes midBuf (prev_stages narrowed to STAGE_FRAGMENT!) */
            struct wmtcmd_compute_setpso cs0 = {0}; struct wmtcmd_compute_settexture cs1 = {0};
            struct wmtcmd_compute_setbuffer cs2 = {0}; struct wmtcmd_compute_dispatch cs3 = {0};
            cs0.type = WMTComputeCommandSetPSO; cs0.pso = COMPAT_HANDLE(cpso0); cs0.threadgroup_size = (struct WMTSize){1,1,1}; cs0.next.ptr = &cs1;
            cs1.type = WMTComputeCommandSetTexture; cs1.index = 0; cs1.texture = COMPAT_HANDLE(rtA); cs1.next.ptr = &cs2;
            cs2.type = WMTComputeCommandSetBuffer; cs2.index = 0; cs2.buffer = COMPAT_HANDLE(midBuf); cs2.next.ptr = &cs3;
            cs3.type = WMTComputeCommandDispatch; cs3.size = (struct WMTSize){1,1,1};
            DeckMTL4WmtSegment s2 = {0}; s2.kind = DECK_MTL4_WMT_SEG_COMPUTE; s2.cmd_head_ptr = (uint64_t)(uintptr_t)&cs0;
            DeckMTL4WmtBatchReq w2 = {0}; w2.segments_ptr = (uint64_t)(uintptr_t)&s2; w2.segment_count = 1; w2.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY;
            CHECK(deck_mtl4_execute_wmt_batch(q, &w2) == 1, "5f inter-batch B2 iter=%u", it);

            /* Batch 3: Render reads midBuf -> writes rtB, then Compute reads rtB -> finalBuf (prev_stages narrowed to STAGE_DISPATCH!) */
            struct WMTRenderPassInfo rpiB = {0};
            rpiB.colors[0].texture = COMPAT_HANDLE(rtB);
            rpiB.colors[0].load_action = (enum WMTLoadAction)MTLLoadActionClear;
            rpiB.colors[0].store_action = (enum WMTStoreAction)MTLStoreActionStore;
            struct wmtcmd_render_setpso rb0 = {0}; struct wmtcmd_render_setbuffer rb1 = {0}; struct wmtcmd_render_draw rb2 = {0};
            rb0.type = WMTRenderCommandSetPSO; rb0.pso = COMPAT_HANDLE(rpso0); rb0.next.ptr = &rb1;
            rb1.type = WMTRenderCommandSetFragmentBuffer; rb1.index = 0; rb1.buffer = COMPAT_HANDLE(midBuf); rb1.next.ptr = &rb2;
            rb2.type = WMTRenderCommandDraw; rb2.primitive_type = (enum WMTPrimitiveType)MTLPrimitiveTypeTriangle; rb2.vertex_count = 3; rb2.instance_count = 1;
            cs1.texture = COMPAT_HANDLE(rtB); cs2.buffer = COMPAT_HANDLE(finalBuf);
            DeckMTL4WmtSegment s3[2]; memset(s3, 0, sizeof(s3));
            s3[0].kind = DECK_MTL4_WMT_SEG_RENDER; s3[0].render_pass_ptr = (uint64_t)(uintptr_t)&rpiB; s3[0].cmd_head_ptr = (uint64_t)(uintptr_t)&rb0;
            s3[1].kind = DECK_MTL4_WMT_SEG_COMPUTE; s3[1].cmd_head_ptr = (uint64_t)(uintptr_t)&cs0;
            DeckMTL4WmtBatchReq w3 = {0}; w3.segments_ptr = (uint64_t)(uintptr_t)s3; w3.segment_count = 2;
            w3.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            CHECK(deck_mtl4_execute_wmt_batch(q, &w3) == 1, "5f inter-batch B3 iter=%u", it);

            const float *got = (const float *)[finalBuf contents];
            float exp0 = col[0] * 0.25f;
            CHECK(fabsf(got[0] - exp0) < 1e-4f && fabsf(got[1] - 0.1f) < 1e-4f,
                  "5f inter-batch stale read iter=%u got=(%.4f,%.4f) exp=(%.4f,0.1000)", it, got[0], got[1], exp0);
        }
        COMPAT_RELEASE(rtA); COMPAT_RELEASE(rtB); COMPAT_RELEASE(midBuf); COMPAT_RELEASE(finalBuf);
        COMPAT_RELEASE(rpso0); COMPAT_RELEASE(cpso0);
        printf("  [PASS] 5f anti-aliasing buffer-backed texture + inter-batch Render->Compute->Render: 32/32 exact\n");
    }

    /* 5g: Audit regression #1b — op 54 unwaited Compute between WMT Render and WMT Blit must NOT
     *     overwrite q->last_batch_end_stages (must preserve STAGE_FRAGMENT!). Also test empty
     *     waited Render + unwaited Compute in one op 54 batch, and WMT_DIRECT=0 legacy path. */
    {
        NSString *gSrc =
            @"#include <metal_stdlib>\n"
            @"using namespace metal;\n"
            @"struct VOut { float4 pos [[position]]; };\n"
            @"vertex VOut vs_g(uint vid [[vertex_id]]) {\n"
            @"    float2 p[3] = { float2(-1,-1), float2(3,-1), float2(-1,3) };\n"
            @"    VOut o; o.pos = float4(p[vid], 0, 1); return o;\n"
            @"}\n"
            @"fragment float4 fs_g(constant float4 &c [[buffer(0)]]) { return c; }\n"
            @"kernel void noop_work(device uint *b [[buffer(0)]], constant uint &v [[buffer(1)]],\n"
            @"                      uint tid [[thread_position_in_grid]]) {\n"
            @"    if (tid == 0) b[0] = v;\n"
            @"}\n";
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:gSrc options:nil error:&err];
        id<MTLFunction> fv = [lib newFunctionWithName:@"vs_g"];
        id<MTLFunction> ff = [lib newFunctionWithName:@"fs_g"];
        id<MTLFunction> fk = [lib newFunctionWithName:@"noop_work"];
        MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
        rpd.vertexFunction = fv; rpd.fragmentFunction = ff;
        rpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
        id<MTLRenderPipelineState> rpso = [dev newRenderPipelineStateWithDescriptor:rpd error:&err];
        id<MTLComputePipelineState> cpso = [dev newComputePipelineStateWithFunction:fk error:&err];
        COMPAT_RELEASE(rpd); COMPAT_RELEASE(fv); COMPAT_RELEASE(ff); COMPAT_RELEASE(fk); COMPAT_RELEASE(lib);
        CHECK(rpso && cpso, "5g PSOs failed");

        const uint32_t GW = 32u, GH = 32u;
        const size_t GROW = (size_t)GW * 16u;
        const size_t GBYTES = GROW * GH;
        MTLTextureDescriptor *gtd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
                                                                                       width:GW height:GH mipmapped:NO];
        gtd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        gtd.storageMode = MTLStorageModePrivate;
        id<MTLTexture> rtG = [dev newTextureWithDescriptor:gtd];
        id<MTLTexture> rtDummy = [dev newTextureWithDescriptor:gtd];
        id<MTLBuffer> dummyBuf = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
        id<MTLBuffer> readBuf  = [dev newBufferWithLength:GBYTES options:MTLResourceStorageModeShared];

        deck_mtl4_set_wmt_direct(1);
        deck_mtl4_set_barrier_narrow(1);
        for (uint32_t it = 0; it < 32u; it++) {
            float col[4] = { (float)(it + 1u) * 0.25f, 0.75f, 0.125f, 1.0f };
            memset([readBuf contents], 0, GBYTES);

            /* Batch 1: WMT direct Render writes rtG (end_stages -> STAGE_FRAGMENT) */
            struct WMTRenderPassInfo rpi = {0};
            rpi.colors[0].texture = COMPAT_HANDLE(rtG);
            rpi.colors[0].load_action = (enum WMTLoadAction)MTLLoadActionClear;
            rpi.colors[0].store_action = (enum WMTStoreAction)MTLStoreActionStore;
            struct wmtcmd_render_setpso rs0 = {0};
            struct wmtcmd_render_setbytes rs1 = {0};
            struct wmtcmd_render_draw rs2 = {0};
            rs0.type = WMTRenderCommandSetPSO; rs0.pso = COMPAT_HANDLE(rpso); rs0.next.ptr = &rs1;
            rs1.type = WMTRenderCommandSetFragmentBytes; rs1.index = 0; rs1.bytes.ptr = col; rs1.length = sizeof(col); rs1.next.ptr = &rs2;
            rs2.type = WMTRenderCommandDraw; rs2.primitive_type = (enum WMTPrimitiveType)MTLPrimitiveTypeTriangle;
            rs2.vertex_count = 3; rs2.instance_count = 1;
            DeckMTL4WmtSegment s1 = {0};
            s1.kind = DECK_MTL4_WMT_SEG_RENDER;
            s1.render_pass_ptr = (uint64_t)(uintptr_t)&rpi;
            s1.cmd_head_ptr = (uint64_t)(uintptr_t)&rs0;
            DeckMTL4WmtBatchReq w1 = {0};
            w1.segments_ptr = (uint64_t)(uintptr_t)&s1; w1.segment_count = 1;
            w1.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY;
            CHECK(deck_mtl4_execute_wmt_batch(q, &w1) == 1, "5g B1 iter=%u failed", it);
            CHECK(q->last_batch_end_stages == DECK_MTL4_STAGE_FRAGMENT,
                  "5g B1 expected STAGE_FRAGMENT, got 0x%x", q->last_batch_end_stages);

            /* Batch 2: op 54 Compute with wait_queue_stages=0 (and on odd iters, preceded by an empty
             *          0-draw render pass with wait_queue_stages=ALL) -> MUST preserve STAGE_FRAGMENT! */
            DeckMTL4BatchBuilder bb;
            deck_mtl4_bb_init_heap(&bb, 2048);
            if ((it & 1u) != 0u) {
                DeckMTL4CmdBeginRenderPass *erp = (DeckMTL4CmdBeginRenderPass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*erp));
                erp->wait_queue_stages = DECK_MTL4_STAGE_ALL;
                erp->colors[0].texture = COMPAT_HANDLE(rtDummy);
                erp->colors[0].load_action = MTLLoadActionClear;
                erp->colors[0].store_action = MTLStoreActionDontCare;
                deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));
            }
            DeckMTL4CmdBeginComputePass *cp = (DeckMTL4CmdBeginComputePass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
            cp->wait_queue_stages = 0;
            cp->wait_before_stages = 0;
            DeckMTL4CmdSetPSO *sp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp));
            sp->pso = COMPAT_HANDLE(cpso); sp->tg_width = 1; sp->tg_height = 1; sp->tg_depth = 1;
            DeckMTL4CmdSetBuffer *sb = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*sb));
            sb->stage = DECK_MTL4_SHADER_COMPUTE; sb->index = 0; sb->buffer_handle = COMPAT_HANDLE(dummyBuf);
            DeckMTL4CmdSetBytes *sby = (DeckMTL4CmdSetBytes *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*sby) + sizeof(uint32_t));
            sby->stage = DECK_MTL4_SHADER_COMPUTE; sby->index = 1; sby->length = sizeof(uint32_t);
            memcpy(sby + 1, &it, sizeof(uint32_t));
            DeckMTL4CmdDispatch *dp = (DeckMTL4CmdDispatch *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*dp));
            dp->gx = 1; dp->gy = 1; dp->gz = 1;
            deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
            DeckMTL4BatchReq b2 = {0};
            b2.cmds_ptr = (uint64_t)(uintptr_t)bb.buf; b2.cmds_bytes = (uint64_t)bb.used;
            b2.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY;
            int ok2 = deck_mtl4_execute_batch(q, &b2);
            deck_mtl4_bb_destroy(&bb);
            CHECK(ok2 == 1, "5g B2 iter=%u failed reason=%u", it, b2.out_fallback_reason);
            CHECK((q->last_batch_end_stages & (DECK_MTL4_STAGE_FRAGMENT | DECK_MTL4_STAGE_DISPATCH)) ==
                  (DECK_MTL4_STAGE_FRAGMENT | DECK_MTL4_STAGE_DISPATCH),
                  "5g B2 iter=%u lost STAGE_FRAGMENT (got 0x%x)", it, q->last_batch_end_stages);

            /* Batch 3: WMT direct Blit copies rtG -> readBuf (must wait on FRAGMENT!) */
            struct wmtcmd_blit_copy_from_texture_to_buffer t2b = {0};
            t2b.type = WMTBlitCommandCopyFromTextureToBuffer;
            t2b.src = COMPAT_HANDLE(rtG);
            t2b.size = (struct WMTSize){GW, GH, 1};
            t2b.dst = COMPAT_HANDLE(readBuf);
            t2b.bytes_per_row = (uint32_t)GROW;
            t2b.bytes_per_image = (uint32_t)GBYTES;
            DeckMTL4WmtSegment s3 = {0};
            s3.kind = DECK_MTL4_WMT_SEG_BLIT;
            s3.cmd_head_ptr = (uint64_t)(uintptr_t)&t2b;
            DeckMTL4WmtBatchReq w3 = {0};
            w3.segments_ptr = (uint64_t)(uintptr_t)&s3; w3.segment_count = 1;
            w3.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            CHECK(deck_mtl4_execute_wmt_batch(q, &w3) == 1, "5g B3 iter=%u failed", it);

            const float *px = (const float *)[readBuf contents];
            const float *pxEnd = px + ((size_t)GW * GH - 1u) * 4u;
            CHECK(fabsf(px[0] - col[0]) < 1e-4f && fabsf(px[1] - col[1]) < 1e-4f &&
                  fabsf(pxEnd[0] - col[0]) < 1e-4f && fabsf(pxEnd[2] - col[2]) < 1e-4f,
                  "5g B3 stale read iter=%u got=(%.4f,%.4f) exp=(%.4f,%.4f)",
                  it, px[0], px[1], col[0], col[1]);
        }

        /* Sentinel preservation: DECK_MTL4_STAGE_ALL + partial-wait op 54 batch must keep
         * DECK_MTL4_STAGE_ALL intact (never bit-clear out of the 0x7fffffff sentinel),
         * while full wait_queue_stages == DECK_MTL4_STAGE_ALL narrows cleanly to DISPATCH. */
        {
            const uint32_t partial_waits[2] = { DECK_MTL4_STAGE_FRAGMENT, 0xFFu };
            for (int pw = 0; pw < 2; pw++) {
                q->last_batch_end_stages = DECK_MTL4_STAGE_ALL;
                DeckMTL4BatchBuilder pb;
                deck_mtl4_bb_init_heap(&pb, 1024);
                DeckMTL4CmdBeginComputePass *cp = (DeckMTL4CmdBeginComputePass *)deck_mtl4_bb_append(&pb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
                cp->wait_queue_stages = partial_waits[pw];
                cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
                DeckMTL4CmdSetPSO *sp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&pb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp));
                sp->pso = COMPAT_HANDLE(cpso); sp->tg_width = 1; sp->tg_height = 1; sp->tg_depth = 1;
                DeckMTL4CmdSetBuffer *sb = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&pb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*sb));
                sb->stage = DECK_MTL4_SHADER_COMPUTE; sb->index = 0; sb->buffer_handle = COMPAT_HANDLE(dummyBuf);
                uint32_t tag = (uint32_t)(0x900u + pw);
                DeckMTL4CmdSetBytes *sby = (DeckMTL4CmdSetBytes *)deck_mtl4_bb_append(&pb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*sby) + sizeof(uint32_t));
                sby->stage = DECK_MTL4_SHADER_COMPUTE; sby->index = 1; sby->length = sizeof(uint32_t);
                memcpy(sby + 1, &tag, sizeof(uint32_t));
                DeckMTL4CmdDispatch *dp = (DeckMTL4CmdDispatch *)deck_mtl4_bb_append(&pb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*dp));
                dp->gx = 1; dp->gy = 1; dp->gz = 1;
                deck_mtl4_bb_append(&pb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
                DeckMTL4BatchReq preq = {0};
                preq.cmds_ptr = (uint64_t)(uintptr_t)pb.buf; preq.cmds_bytes = (uint64_t)pb.used;
                preq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
                int pok = deck_mtl4_execute_batch(q, &preq);
                deck_mtl4_bb_destroy(&pb);
                CHECK(pok == 1, "5g STAGE_ALL partial-wait pw=%d failed", pw);
                CHECK(q->last_batch_end_stages == DECK_MTL4_STAGE_ALL,
                      "5g STAGE_ALL corrupted by partial wait 0x%x -> got 0x%x",
                      partial_waits[pw], q->last_batch_end_stages);
            }
            /* Full STAGE_ALL wait DOES retire STAGE_ALL and narrow to DISPATCH */
            {
                q->last_batch_end_stages = DECK_MTL4_STAGE_ALL;
                DeckMTL4BatchBuilder fb;
                deck_mtl4_bb_init_heap(&fb, 1024);
                DeckMTL4CmdBeginComputePass *cp = (DeckMTL4CmdBeginComputePass *)deck_mtl4_bb_append(&fb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
                cp->wait_queue_stages = DECK_MTL4_STAGE_ALL;
                cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
                DeckMTL4CmdSetPSO *sp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&fb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp));
                sp->pso = COMPAT_HANDLE(cpso); sp->tg_width = 1; sp->tg_height = 1; sp->tg_depth = 1;
                DeckMTL4CmdSetBuffer *sb = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&fb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*sb));
                sb->stage = DECK_MTL4_SHADER_COMPUTE; sb->index = 0; sb->buffer_handle = COMPAT_HANDLE(dummyBuf);
                uint32_t tag = 0x999u;
                DeckMTL4CmdSetBytes *sby = (DeckMTL4CmdSetBytes *)deck_mtl4_bb_append(&fb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*sby) + sizeof(uint32_t));
                sby->stage = DECK_MTL4_SHADER_COMPUTE; sby->index = 1; sby->length = sizeof(uint32_t);
                memcpy(sby + 1, &tag, sizeof(uint32_t));
                DeckMTL4CmdDispatch *dp = (DeckMTL4CmdDispatch *)deck_mtl4_bb_append(&fb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*dp));
                dp->gx = 1; dp->gy = 1; dp->gz = 1;
                deck_mtl4_bb_append(&fb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
                DeckMTL4BatchReq freq = {0};
                freq.cmds_ptr = (uint64_t)(uintptr_t)fb.buf; freq.cmds_bytes = (uint64_t)fb.used;
                freq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
                int fok = deck_mtl4_execute_batch(q, &freq);
                deck_mtl4_bb_destroy(&fb);
                CHECK(fok == 1 && q->last_batch_end_stages == DECK_MTL4_STAGE_DISPATCH,
                      "5g STAGE_ALL full wait expected STAGE_DISPATCH, got ok=%d stages=0x%x",
                      fok, q->last_batch_end_stages);
            }
        }
        COMPAT_RELEASE(rtG); COMPAT_RELEASE(rtDummy); COMPAT_RELEASE(dummyBuf); COMPAT_RELEASE(readBuf);
        COMPAT_RELEASE(rpso); COMPAT_RELEASE(cpso);
        printf("  [PASS] 5g op54 unwaited/partial-wait Compute stage tracking: STAGE_FRAGMENT & STAGE_ALL preserved, 32/32 exact\n");
    }

    /* 5h: Audit regression #4b — ANTI-ALIASING FALSIFICATION #4: Two distinct MTLTexture
     *     handles backed by the SAME IOSurfaceRef MUST take conservative intra-encoder barriers. */
    {
        const uint32_t IW = 64u, IH = 64u;
        const size_t IROW = (size_t)IW * 4u;
        const size_t IBYTES = IROW * IH;
        NSDictionary *props = @{
            COMPAT_CF_BRIDGE(id, kIOSurfaceWidth): @(IW),
            COMPAT_CF_BRIDGE(id, kIOSurfaceHeight): @(IH),
            COMPAT_CF_BRIDGE(id, kIOSurfaceBytesPerElement): @(4),
            COMPAT_CF_BRIDGE(id, kIOSurfaceBytesPerRow): @(IROW),
            COMPAT_CF_BRIDGE(id, kIOSurfaceAllocSize): @(IBYTES),
            COMPAT_CF_BRIDGE(id, kIOSurfacePixelFormat): @(0x42475241u) /* 'BGRA' */
        };
        IOSurfaceRef surf = IOSurfaceCreate(COMPAT_CF_BRIDGE(CFDictionaryRef, props));
        CHECK(surf != NULL, "5h IOSurfaceCreate failed");

        MTLTextureDescriptor *itd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                       width:IW height:IH mipmapped:NO];
        itd.usage = MTLTextureUsageShaderRead;
        itd.storageMode = MTLStorageModeShared;
        id<MTLTexture> ioTexA = [dev newTextureWithDescriptor:itd iosurface:surf plane:0];
        id<MTLTexture> ioTexB = [dev newTextureWithDescriptor:itd iosurface:surf plane:0];
        id<MTLBuffer> srcBuf  = [dev newBufferWithLength:IBYTES options:MTLResourceStorageModeShared];
        id<MTLBuffer> dstBuf  = [dev newBufferWithLength:IBYTES options:MTLResourceStorageModeShared];
        CHECK(ioTexA != nil && ioTexB != nil && ioTexA != ioTexB, "5h distinct IOSurface textures setup failed");
        CHECK([ioTexA iosurface] != NULL && [ioTexB iosurface] != NULL, "5h textures missing iosurface ref");

        deck_mtl4_set_wmt_direct(1);
        deck_mtl4_set_barrier_narrow(1);
        uint64_t io_barriers = 0;
        for (uint32_t it = 0; it < 16u; it++) {
            uint8_t pat = (uint8_t)(0x41u + it * 7u);
            memset([srcBuf contents], pat, IBYTES);
            memset([dstBuf contents], 0, IBYTES);
            struct wmtcmd_blit_copy_from_buffer_to_texture b2t = {0};
            struct wmtcmd_blit_copy_from_texture_to_buffer t2b = {0};
            b2t.type = WMTBlitCommandCopyFromBufferToTexture;
            b2t.src = COMPAT_HANDLE(srcBuf);
            b2t.bytes_per_row = (uint32_t)IROW; b2t.bytes_per_image = (uint32_t)IBYTES;
            b2t.size = (struct WMTSize){IW, IH, 1};
            b2t.dst = COMPAT_HANDLE(ioTexA);
            b2t.next.ptr = &t2b;
            t2b.type = WMTBlitCommandCopyFromTextureToBuffer;
            t2b.src = COMPAT_HANDLE(ioTexB);
            t2b.size = (struct WMTSize){IW, IH, 1};
            t2b.dst = COMPAT_HANDLE(dstBuf);
            t2b.bytes_per_row = (uint32_t)IROW; t2b.bytes_per_image = (uint32_t)IBYTES;
            t2b.next.ptr = NULL;

            DeckMTL4WmtSegment seg = {0};
            seg.kind = DECK_MTL4_WMT_SEG_BLIT;
            seg.cmd_head_ptr = (uint64_t)(uintptr_t)&b2t;
            DeckMTL4Stats st0, st1;
            deck_mtl4_queue_get_stats(q, &st0);
            DeckMTL4WmtBatchReq wreq = {0};
            wreq.segments_ptr = (uint64_t)(uintptr_t)&seg; wreq.segment_count = 1;
            wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            CHECK(deck_mtl4_execute_wmt_batch(q, &wreq) == 1, "5h IOSurface alias iter=%u failed", it);
            deck_mtl4_queue_get_stats(q, &st1);
            io_barriers += (st1.intra_encoder_barriers - st0.intra_encoder_barriers);

            const uint8_t *p = (const uint8_t *)[dstBuf contents];
            for (size_t k = 0; k < IBYTES; k += 257u) {
                CHECK(p[k] == pat, "5h IOSurface alias stale read iter=%u off=%zu got=0x%02x exp=0x%02x",
                      it, k, p[k], pat);
            }
            CHECK(p[IBYTES - 1] == pat, "5h IOSurface alias tail stale read iter=%u", it);
        }
        COMPAT_RELEASE(ioTexA); COMPAT_RELEASE(ioTexB); COMPAT_RELEASE(srcBuf); COMPAT_RELEASE(dstBuf);
        CFRelease(surf);
        CHECK(io_barriers == 16u, "5h expected 16 conservative barriers for IOSurface-aliased textures, got %llu",
              (unsigned long long)io_barriers);
        printf("  [PASS] 5h anti-aliasing IOSurface distinct handles: 16/16 barriers emitted, 0 stale reads\n");
    }

    deck_mtl4_set_wmt_direct(-1);
    deck_mtl4_set_barrier_narrow(-1);
    g_pass++;
    return 1;
}
#endif

/* ---- Test 6: M3 Lazy Slot Init (F0-2) & Clean Fresh rp_desc (F0-1) ------ */
static int test_m3_lazy_slots_and_f0_opt(id<MTLDevice> dev) {
    printf("--- Test 6: M3 Lazy Slots (F0-2) & Fresh rp_desc (F0-1) ---\n");
    /* 6a: Lazy mode (default = 0) warms slots[0..3], leaves slots[4..15] NULL */
    deck_mtl4_set_eager_slots(0);
    DeckMTL4Queue *lq = deck_mtl4_queue_create(dev, nil, 0, 0);
    CHECK(lq != NULL, "6a lazy queue create failed");
    CHECK(lq->slot_count == DECK_MTL4_ALLOCATOR_SLOTS, "6a slot_count=%u", lq->slot_count);
    for (uint32_t i = 0; i < 4u; i++) {
        CHECK(lq->slots[i].allocator != NULL && lq->slots[i].cmdbuf != NULL && lq->slots[i].scratch_buf != NULL,
              "6a warm slot %u missing objects", i);
        CHECK(lq->slots[i].rp_dirty_colors == 0 && lq->slots[i].rp_dirty_depth == 0 &&
              lq->slots[i].rp_dirty_stencil == 0 && lq->slots[i].rp_dirty_dims == 0 &&
              lq->slots[i].rp_dirty_vis == 0,
              "6a fresh slot %u expected clean rp_dirty_* == 0", i);
    }
    for (uint32_t i = 4u; i < lq->slot_count; i++) {
        CHECK(lq->slots[i].allocator == NULL && lq->slots[i].cmdbuf == NULL && lq->slots[i].scratch_buf == NULL,
              "6a cold slot %u should be uninitialized initially", i);
    }

    /* Drive 8 ROUND_ROBIN batches using inline SetBytes so slots[4..7] grow on demand
     * and their new scratch_bufs are committed to internal_rset before GPU execution. */
    NSString *src =
        @"#include <metal_stdlib>\n"
        @"using namespace metal;\n"
        @"kernel void write_inline(constant uint &val [[buffer(0)]],\n"
        @"                         device uint *outBuf [[buffer(1)]],\n"
        @"                         uint tid [[thread_position_in_grid]]) {\n"
        @"    if (tid == 0) outBuf[0] = val ^ 0x13572468u;\n"
        @"}\n";
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
    id<MTLFunction> fn = [lib newFunctionWithName:@"write_inline"];
    id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithFunction:fn error:&err];
    COMPAT_RELEASE(fn); COMPAT_RELEASE(lib);
    CHECK(pso != nil, "6a PSO failed");

    id<MTLBuffer> outBufs[8];
    for (uint32_t i = 0; i < 8u; i++) {
        outBufs[i] = [dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
        *(uint32_t *)[outBufs[i] contents] = 0;
        uint32_t val = 0xAA000000u + i * 0x1111u;
        DeckMTL4BatchBuilder bb;
        deck_mtl4_bb_init_heap(&bb, 1024);
        DeckMTL4CmdBeginComputePass *cp = (DeckMTL4CmdBeginComputePass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
        cp->wait_queue_stages = DECK_MTL4_STAGE_ALL; cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
        DeckMTL4CmdSetPSO *sp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp));
        sp->pso = COMPAT_HANDLE(pso); sp->tg_width = 1; sp->tg_height = 1; sp->tg_depth = 1;
        DeckMTL4CmdSetBytes *sby = (DeckMTL4CmdSetBytes *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*sby) + sizeof(uint32_t));
        sby->stage = DECK_MTL4_SHADER_COMPUTE; sby->index = 0; sby->length = sizeof(uint32_t);
        memcpy(sby + 1, &val, sizeof(uint32_t));
        DeckMTL4CmdSetBuffer *sb = (DeckMTL4CmdSetBuffer *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*sb));
        sb->stage = DECK_MTL4_SHADER_COMPUTE; sb->index = 1; sb->buffer_handle = COMPAT_HANDLE(outBufs[i]);
        DeckMTL4CmdDispatch *dp = (DeckMTL4CmdDispatch *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*dp));
        dp->gx = 1; dp->gy = 1; dp->gz = 1;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4BatchReq req = {0};
        req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
        req.cmds_bytes = (uint64_t)bb.used;
        req.flags = DECK_MTL4_BATCH_FLAG_ROUND_ROBIN | DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY |
                    ((i == 7u) ? DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE : 0u);
        int ok = deck_mtl4_execute_batch(lq, &req);
        deck_mtl4_bb_destroy(&bb);
        CHECK(ok == 1, "6a round-robin batch %u failed reason=%u", i, req.out_fallback_reason);
    }
    for (uint32_t i = 0; i < 8u; i++) {
        CHECK(lq->slots[i].allocator != NULL, "6a slot %u should be initialized after 8 RR batches", i);
        uint32_t got = *(const uint32_t *)[outBufs[i] contents];
        uint32_t exp = (0xAA000000u + i * 0x1111u) ^ 0x13572468u;
        CHECK(got == exp, "6a slot %u inline output mismatch got=0x%08x exp=0x%08x", i, got, exp);
        COMPAT_RELEASE(outBufs[i]);
    }
    for (uint32_t i = 8u; i < lq->slot_count; i++) {
        CHECK(lq->slots[i].allocator == NULL, "6a unused slot %u should stay NULL", i);
    }
    deck_mtl4_queue_drain_feedback(lq, 5000, 2000);
    DeckMTL4FeedbackQuery lfb;
    memset(&lfb, 0, sizeof(lfb));
    deck_mtl4_queue_get_feedback(lq, &lfb);
    CHECK(lfb.batches_gpu_errors == 0 && lfb.faulted == 0, "6a lazy queue faulted");
    deck_mtl4_queue_destroy(lq);
    COMPAT_RELEASE(pso);

    /* 6b: Eager mode (1) pre-initializes all 16 slots */
    deck_mtl4_set_eager_slots(1);
    DeckMTL4Queue *eq = deck_mtl4_queue_create(dev, nil, 0, 0);
    CHECK(eq != NULL, "6b eager queue create failed");
    for (uint32_t i = 0; i < eq->slot_count; i++) {
        CHECK(eq->slots[i].allocator != NULL && eq->slots[i].scratch_buf != NULL,
              "6b eager slot %u missing objects", i);
    }
    deck_mtl4_queue_destroy(eq);
    deck_mtl4_set_eager_slots(-1);

    printf("  [PASS] Lazy slots (4 warm -> 8 on-demand, 8..15 NULL), F0-1 clean rp_desc, Eager=1 (16/16)\n");
    g_pass++;
    return 1;
}

/* ---- Test 7: M3 DeckPipelineArchive Mesh Render Pipeline Round-Trip ----- */
static int test_m3_mesh_pipeline_archive(id<MTLDevice> dev, DeckMTL4Queue *q) {
    printf("--- Test 7: M3 DeckPipelineArchive Mesh PSO Round-Trip ---\n");
    if (!deck_arch_device_supports_mtl4(dev)) {
        printf("  [SKIP] Device does not support Metal 4 pipeline archives\n");
        g_pass++;
        return 1;
    }
    char dir_tmpl[] = "/tmp/deck_m3_mesh_arch_XXXXXX";
    char *arch_dir = mkdtemp(dir_tmpl);
    CHECK(arch_dir != NULL, "7 mkdtemp failed");

    NSString *src =
        @"#include <metal_stdlib>\n"
        @"using namespace metal;\n"
        @"struct ArchPayload { float4 col; };\n"
        @"struct ArchVert { float4 pos [[position]]; float4 col; };\n"
        @"using ArchMesh = metal::mesh<ArchVert, void, 3, 1, topology::triangle>;\n"
        @"[[object]] void arch_obj(object_data ArchPayload &p [[payload]],\n"
        @"                         mesh_grid_properties mgp,\n"
        @"                         uint tid [[thread_index_in_threadgroup]]) {\n"
        @"    if (tid == 0) { p.col = float4(0.25f, 0.75f, 0.5f, 1.0f); mgp.set_threadgroups_per_grid(uint3(1,1,1)); }\n"
        @"}\n"
        @"[[mesh]] void arch_mesh(ArchMesh out, const object_data ArchPayload &p [[payload]],\n"
        @"                        uint tid [[thread_index_in_threadgroup]]) {\n"
        @"    if (tid == 0) {\n"
        @"        out.set_primitive_count(1);\n"
        @"        float2 pts[3] = { float2(-1,-1), float2(3,-1), float2(-1,3) };\n"
        @"        for (uint i = 0; i < 3; i++) {\n"
        @"            ArchVert v; v.pos = float4(pts[i], 0, 1); v.col = p.col;\n"
        @"            out.set_vertex(i, v); out.set_index(i, i);\n"
        @"        }\n"
        @"    }\n"
        @"}\n"
        @"fragment float4 arch_frag(ArchVert in [[stage_in]]) { return in.col; }\n";
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
    CHECK(lib != nil, "7 compile mesh shader failed: %s", err ? err.localizedDescription.UTF8String : "?");
    id<MTLFunction> fo = [lib newFunctionWithName:@"arch_obj"];
    id<MTLFunction> fm = [lib newFunctionWithName:@"arch_mesh"];
    id<MTLFunction> ff = [lib newFunctionWithName:@"arch_frag"];
    CHECK(fo && fm && ff, "7 mesh functions missing");
    deck_arch_tag_function(fo, lib, @"arch_obj", nil);
    deck_arch_tag_function(fm, lib, @"arch_mesh", nil);
    deck_arch_tag_function(ff, lib, @"arch_frag", nil);

    MTLMeshRenderPipelineDescriptor *mpd = [[MTLMeshRenderPipelineDescriptor alloc] init];
    mpd.objectFunction = fo;
    mpd.meshFunction = fm;
    mpd.fragmentFunction = ff;
    mpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    mpd.payloadMemoryLength = 16;

    /* Pass 1: Cold archive -> compile miss -> flush to disk */
    struct deck_pipeline_archive a1;
    deck_arch_init(&a1);
    CHECK(deck_arch_set_dir(&a1, arch_dir) == 1, "7 a1 set_dir failed");
    id<MTLRenderPipelineState> pso1 = deck_arch_new_mesh_pso(&a1, dev, mpd, MTLPipelineOptionNone, 0, &err);
    CHECK(pso1 != nil, "7 a1 deck_arch_new_mesh_pso failed: %s", err ? err.localizedDescription.UTF8String : "?");
    struct deck_archive_stats st1;
    deck_arch_get_stats(&a1, &st1);
    CHECK(st1.mode == 4u && st1.misses == 1u && st1.hits == 0u,
          "7 a1 expected mode=4 misses=1 hits=0, got mode=%llu misses=%llu hits=%llu",
          (unsigned long long)st1.mode, (unsigned long long)st1.misses, (unsigned long long)st1.hits);
    /* 7b: logic_op_enabled=1 MUST bypass Metal 4 archive cleanly (no hit/miss change) */
    id<MTLRenderPipelineState> psoLogic = deck_arch_new_mesh_pso(&a1, dev, mpd, MTLPipelineOptionNone, 1, &err);
    CHECK(psoLogic != nil, "7b logic_op_enabled=1 M3 fallback failed");
    deck_arch_get_stats(&a1, &st1);
    CHECK(st1.misses == 1u && st1.hits == 0u,
          "7b logic_op_enabled=1 should bypass M4 archive, got misses=%llu hits=%llu",
          (unsigned long long)st1.misses, (unsigned long long)st1.hits);
    /* 7c: supportIndirectCommandBuffers=YES must hash distinctly & round-trip as ICB-enabled */
    mpd.supportIndirectCommandBuffers = YES;
    id<MTLRenderPipelineState> psoIcb1 = deck_arch_new_mesh_pso(&a1, dev, mpd, MTLPipelineOptionNone, 0, &err);
    CHECK(psoIcb1 != nil && psoIcb1.supportIndirectCommandBuffers == YES,
          "7c ICB mesh PSO compile failed or dropped supportIndirectCommandBuffers");
    deck_arch_get_stats(&a1, &st1);
    CHECK(st1.misses == 2u && st1.hits == 0u,
          "7c ICB mesh PSO expected distinct miss=2, got misses=%llu hits=%llu",
          (unsigned long long)st1.misses, (unsigned long long)st1.hits);
    deck_arch_flush(&a1, 1);
    deck_arch_get_stats(&a1, &st1);
    CHECK(st1.chunks >= 1u, "7 a1 expected >=1 flushed chunk, got %llu", (unsigned long long)st1.chunks);
    deck_arch_destroy(&a1, 0);

    /* Pass 2: Fresh archive instance reloading same dir -> MUST HIT archive for both non-ICB & ICB! */
    struct deck_pipeline_archive a2;
    deck_arch_init(&a2);
    CHECK(deck_arch_set_dir(&a2, arch_dir) == 1, "7 a2 set_dir failed");
    mpd.supportIndirectCommandBuffers = NO;
    id<MTLRenderPipelineState> pso2 = deck_arch_new_mesh_pso(&a2, dev, mpd, MTLPipelineOptionNone, 0, &err);
    CHECK(pso2 != nil && pso2.supportIndirectCommandBuffers == NO, "7 a2 non-ICB mesh reload failed");
    mpd.supportIndirectCommandBuffers = YES;
    id<MTLRenderPipelineState> psoIcb2 = deck_arch_new_mesh_pso(&a2, dev, mpd, MTLPipelineOptionNone, 0, &err);
    CHECK(psoIcb2 != nil && psoIcb2.supportIndirectCommandBuffers == YES,
          "7c a2 ICB mesh reload failed or lost supportIndirectCommandBuffers");
    struct deck_archive_stats st2;
    deck_arch_get_stats(&a2, &st2);
    CHECK(st2.mode == 4u && st2.hits == 2u && st2.misses == 0u,
          "7 a2 expected archive HITs (mode=4 hits=2 misses=0), got mode=%llu hits=%llu misses=%llu",
          (unsigned long long)st2.mode, (unsigned long long)st2.hits, (unsigned long long)st2.misses);

    /* Verify reloaded Mesh PSO renders exact expected pixels on Metal 4 */
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
                                                                                  width:16 height:16 mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    id<MTLTexture> rt = [dev newTextureWithDescriptor:td];
    id<MTLBuffer> readBuf = [dev newBufferWithLength:16u * 16u * 16u options:MTLResourceStorageModeShared];
    memset([readBuf contents], 0, 16u * 16u * 16u);

    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 4096);
    DeckMTL4CmdBeginRenderPass *rp = (DeckMTL4CmdBeginRenderPass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
    rp->hdr.flags = 1u;
    rp->colors[0].texture = COMPAT_HANDLE(rt);
    rp->colors[0].load_action = MTLLoadActionClear;
    rp->colors[0].store_action = MTLStoreActionStore;
    DeckMTL4CmdSetPSO *sp = (DeckMTL4CmdSetPSO *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
    sp->pso = COMPAT_HANDLE(pso2);
    DeckMTL4CmdDrawMesh *dm = (DeckMTL4CmdDrawMesh *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW_MESH, sizeof(*dm));
    dm->gx = 1; dm->gy = 1; dm->gz = 1;
    dm->ogx = 1; dm->ogy = 1; dm->ogz = 1;
    dm->mgx = 1; dm->mgy = 1; dm->mgz = 1;
    DeckMTL4CmdEndPass *ep = (DeckMTL4CmdEndPass *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(*ep));
    ep->prod_after_stages = DECK_MTL4_STAGE_FRAGMENT | DECK_MTL4_STAGE_OBJECT | DECK_MTL4_STAGE_MESH;
    ep->prod_before_queue_stages = DECK_MTL4_STAGE_BLIT;
    DeckMTL4CmdCopyT2B *t2b = (DeckMTL4CmdCopyT2B *)deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*t2b));
    t2b->src_texture = COMPAT_HANDLE(rt); t2b->size_w = 16; t2b->size_h = 16; t2b->size_d = 1;
    t2b->dst_buffer = COMPAT_HANDLE(readBuf); t2b->bytes_per_row = 16 * 16; t2b->bytes_per_image = 16 * 16 * 16;
    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    int ok = deck_mtl4_execute_batch(q, &req);
    deck_mtl4_bb_destroy(&bb);
    CHECK(ok == 1, "7 reloaded mesh PSO draw failed reason=%u", req.out_fallback_reason);
    const float *px = (const float *)[readBuf contents];
    CHECK(fabsf(px[0] - 0.25f) < 1e-4f && fabsf(px[1] - 0.75f) < 1e-4f &&
          fabsf(px[2] - 0.50f) < 1e-4f && fabsf(px[3] - 1.00f) < 1e-4f,
          "7 reloaded mesh PSO pixel mismatch got=(%.3f,%.3f,%.3f,%.3f)", px[0], px[1], px[2], px[3]);

    deck_arch_destroy(&a2, 0);
    COMPAT_RELEASE(readBuf); COMPAT_RELEASE(rt);
    COMPAT_RELEASE(pso1); COMPAT_RELEASE(pso2);
    COMPAT_RELEASE(psoLogic); COMPAT_RELEASE(psoIcb1); COMPAT_RELEASE(psoIcb2);
    COMPAT_RELEASE(mpd); COMPAT_RELEASE(fo); COMPAT_RELEASE(fm); COMPAT_RELEASE(ff); COMPAT_RELEASE(lib);
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:arch_dir] error:nil];

    printf("  [PASS] Mesh PSO archive cold miss=2 (non-ICB+ICB), logic_op=1 bypass, reload HIT=2 (misses=0), ICB+pixels exact\n");
    g_pass++;
    return 1;
}

#if defined(DECK_MTL4_ENABLE_WMT_TRANSLATOR)
/* ---- Test 8: M3 WMT Hardware Timestamps (6u/7u + SCALE_NS) + WMT 1536 Auto-Res + Blit Fast-Skip ---- */
static int test_m3_wmt_timestamps_and_scale_ns(id<MTLDevice> dev, DeckMTL4Queue *q) {
    printf("--- Test 8: M3 WMT Hardware Timestamps (6u/7u + SCALE_NS), ct Restore & 1536 Auto-Res ---\n");
    uint64_t freq = deck_mtl4_queue_timestamp_frequency(q);
    CHECK(freq > 0, "8 timestamp frequency == 0");

    NSString *src =
        @"#include <metal_stdlib>\n"
        @"using namespace metal;\n"
        @"kernel void spin_work(device uint *b [[buffer(0)]], constant uint &iters [[buffer(1)]],\n"
        @"                      uint tid [[thread_position_in_grid]]) {\n"
        @"    uint acc = tid ^ iters;\n"
        @"    for (uint i = 0; i < iters; i++) acc = acc * 1664525u + 1013904223u;\n"
        @"    b[tid] = acc;\n"
        @"}\n"
        @"kernel void check_ct(device const uint *a [[buffer(0)]],\n"
        @"                     device const uint *b [[buffer(1)]],\n"
        @"                     device uint *out [[buffer(2)]],\n"
        @"                     uint tid [[thread_position_in_grid]]) {\n"
        @"    if (tid == 0) out[0] = a[0] ^ b[0];\n"
        @"}\n"
        @"kernel void read_slot(device const uint *in0 [[buffer(0)]],\n"
        @"                      device uint *outBuf [[buffer(1)]],\n"
        @"                      constant uint &idx [[buffer(2)]],\n"
        @"                      uint tid [[thread_position_in_grid]]) {\n"
        @"    if (tid == 0) outBuf[idx] = in0[0] ^ 0x5A5A0000u;\n"
        @"}\n";
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
    CHECK(lib != nil, "8 compile shader failed: %s", err ? err.localizedDescription.UTF8String : "?");
    id<MTLFunction> fSpin = [lib newFunctionWithName:@"spin_work"];
    id<MTLFunction> fChk  = [lib newFunctionWithName:@"check_ct"];
    id<MTLFunction> fRead = [lib newFunctionWithName:@"read_slot"];
    id<MTLComputePipelineState> psoSpin = [dev newComputePipelineStateWithFunction:fSpin error:&err];
    id<MTLComputePipelineState> psoChk  = [dev newComputePipelineStateWithFunction:fChk  error:&err];
    id<MTLComputePipelineState> psoRead = [dev newComputePipelineStateWithFunction:fRead error:&err];
    COMPAT_RELEASE(fSpin); COMPAT_RELEASE(fChk); COMPAT_RELEASE(fRead); COMPAT_RELEASE(lib);
    CHECK(psoSpin && psoChk && psoRead, "8 PSOs failed");

    const uint32_t WORK_N = 16384u;
    id<MTLBuffer> workBuf  = [dev newBufferWithLength:(NSUInteger)WORK_N * 4u options:MTLResourceStorageModeShared];
    id<MTLBuffer> rawBuf   = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
    id<MTLBuffer> nsBuf    = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
    id<MTLBuffer> privTs   = [dev newBufferWithLength:64 options:MTLResourceStorageModePrivate];
    id<MTLBuffer> readTs   = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
    id<MTLBuffer> ctBuf0   = [dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> ctBuf1   = [dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> ctOut    = [dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
    *(uint32_t *)[ctBuf0 contents] = 0xCAFE1234u;
    *(uint32_t *)[ctBuf1 contents] = 0xBEEF5678u;

    /* 8a + 8b: Run on BOTH WMT_DIRECT=1 and WMT_DIRECT=0 */
    for (int mode = 0; mode <= 1; mode++) {
        deck_mtl4_set_wmt_direct(mode);
        memset([rawBuf contents], 0, 64);
        memset([nsBuf contents], 0, 64);
        memset([readTs contents], 0, 64);
        *(uint32_t *)[ctOut contents] = 0;

        /* 8a: Raw ticks vs SCALE_NS bit-exact 128-bit match from SAME counter heap entries */
        uint32_t spinIters = 1024u;
        struct wmtcmd_compute_setpso c0 = {0}; struct wmtcmd_compute_setbuffer c1 = {0};
        struct wmtcmd_compute_setbytes c2 = {0}; struct wmtcmd_compute_dispatch c3 = {0};
        c0.type = WMTComputeCommandSetPSO; c0.pso = COMPAT_HANDLE(psoSpin); c0.threadgroup_size = (struct WMTSize){64,1,1}; c0.next.ptr = &c1;
        c1.type = WMTComputeCommandSetBuffer; c1.index = 0; c1.buffer = COMPAT_HANDLE(workBuf); c1.next.ptr = &c2;
        c2.type = WMTComputeCommandSetBytes; c2.index = 1; c2.bytes.ptr = &spinIters; c2.length = 4; c2.next.ptr = &c3;
        c3.type = WMTComputeCommandDispatch; c3.size = (struct WMTSize){WORK_N / 64u, 1, 1};

        DeckMTL4WmtTimestampSeg ts0 = { 0u, 1u, 0u };
        DeckMTL4WmtTimestampSeg ts1 = { 1u, 1u, 0u };
        DeckMTL4WmtResolveTsSeg rRaw = { COMPAT_HANDLE(rawBuf), 8u, 0u, 2u, 0u, 0u };
        DeckMTL4WmtResolveTsSeg rNs  = { COMPAT_HANDLE(nsBuf),  8u, 0u, 2u, DECK_MTL4_TS_RESOLVE_FLAG_SCALE_NS, 0u };

        DeckMTL4WmtSegment segs[5];
        memset(segs, 0, sizeof(segs));
        segs[0].kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP;    segs[0].cmd_head_ptr = (uint64_t)(uintptr_t)&ts0;
        segs[1].kind = DECK_MTL4_WMT_SEG_COMPUTE;            segs[1].cmd_head_ptr = (uint64_t)(uintptr_t)&c0;
        segs[2].kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP;    segs[2].cmd_head_ptr = (uint64_t)(uintptr_t)&ts1;
        segs[3].kind = DECK_MTL4_WMT_SEG_RESOLVE_TIMESTAMPS; segs[3].cmd_head_ptr = (uint64_t)(uintptr_t)&rRaw;
        segs[4].kind = DECK_MTL4_WMT_SEG_RESOLVE_TIMESTAMPS; segs[4].cmd_head_ptr = (uint64_t)(uintptr_t)&rNs;

        DeckMTL4WmtBatchReq wreq = {0};
        wreq.segments_ptr = (uint64_t)(uintptr_t)segs;
        wreq.segment_count = 5;
        wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        CHECK(deck_mtl4_execute_wmt_batch(q, &wreq) == 1,
              "8a mode=%d failed reason=%u op=%u", mode, wreq.out_fallback_reason, wreq.out_unsupported_op);

        const uint64_t *rawP = (const uint64_t *)((const uint8_t *)[rawBuf contents] + 8u);
        const uint64_t *nsP  = (const uint64_t *)((const uint8_t *)[nsBuf contents] + 8u);
        CHECK(rawP[0] > 0 && rawP[1] > rawP[0],
              "8a mode=%d raw ticks invalid: t0=%llu t1=%llu", mode, (unsigned long long)rawP[0], (unsigned long long)rawP[1]);
        for (int k = 0; k < 2; k++) {
            uint64_t exp_ns = (uint64_t)(((__uint128_t)rawP[k] * 1000000000ULL) / freq);
            CHECK(nsP[k] == exp_ns,
                  "8a mode=%d k=%d SCALE_NS mismatch got=%llu exp=%llu (raw=%llu freq=%llu)",
                  mode, k, (unsigned long long)nsP[k], (unsigned long long)exp_ns,
                  (unsigned long long)rawP[k], (unsigned long long)freq);
        }

        /* 8b: Private dst_buffer + SCALE_NS + same-batch Blit readback + deduped ct[0..1] preservation! */
        struct wmtcmd_compute_setpso b0 = {0};
        struct wmtcmd_compute_setbuffer b1 = {0}, b2 = {0}, b3 = {0};
        struct wmtcmd_compute_dispatch b4 = {0};
        b0.type = WMTComputeCommandSetPSO; b0.pso = COMPAT_HANDLE(psoChk); b0.threadgroup_size = (struct WMTSize){1,1,1}; b0.next.ptr = &b1;
        b1.type = WMTComputeCommandSetBuffer; b1.index = 0; b1.buffer = COMPAT_HANDLE(ctBuf0); b1.next.ptr = &b2;
        b2.type = WMTComputeCommandSetBuffer; b2.index = 1; b2.buffer = COMPAT_HANDLE(ctBuf1); b2.next.ptr = &b3;
        b3.type = WMTComputeCommandSetBuffer; b3.index = 2; b3.buffer = COMPAT_HANDLE(ctOut);  b3.next.ptr = &b4;
        b4.type = WMTComputeCommandDispatch;  b4.size = (struct WMTSize){1,1,1};

        /* Second compute segment re-binds SAME ctBuf0/ctBuf1 (hits dedup!) after SCALE_NS resolve */
        struct wmtcmd_compute_setpso b0b = b0;
        struct wmtcmd_compute_setbuffer b1b = b1, b2b = b2, b3b = b3;
        struct wmtcmd_compute_dispatch b4b = b4;
        b0b.next.ptr = &b1b; b1b.next.ptr = &b2b; b2b.next.ptr = &b3b; b3b.next.ptr = &b4b; b4b.next.ptr = NULL;

        DeckMTL4WmtResolveTsSeg rPriv = { COMPAT_HANDLE(privTs), 0u, 0u, 2u, DECK_MTL4_TS_RESOLVE_FLAG_SCALE_NS, 0u };
        struct wmtcmd_blit_copy_from_buffer_to_buffer cpPriv = {0};
        cpPriv.type = WMTBlitCommandCopyFromBufferToBuffer;
        cpPriv.src = COMPAT_HANDLE(privTs); cpPriv.dst = COMPAT_HANDLE(readTs); cpPriv.copy_length = 16u;

        DeckMTL4WmtSegment s2[6];
        memset(s2, 0, sizeof(s2));
        s2[0].kind = DECK_MTL4_WMT_SEG_COMPUTE;            s2[0].cmd_head_ptr = (uint64_t)(uintptr_t)&b0;
        s2[1].kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP;    s2[1].cmd_head_ptr = (uint64_t)(uintptr_t)&ts0;
        s2[2].kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP;    s2[2].cmd_head_ptr = (uint64_t)(uintptr_t)&ts1;
        s2[3].kind = DECK_MTL4_WMT_SEG_RESOLVE_TIMESTAMPS; s2[3].cmd_head_ptr = (uint64_t)(uintptr_t)&rPriv;
        s2[4].kind = DECK_MTL4_WMT_SEG_BLIT;               s2[4].cmd_head_ptr = (uint64_t)(uintptr_t)&cpPriv;
        s2[5].kind = DECK_MTL4_WMT_SEG_COMPUTE;            s2[5].cmd_head_ptr = (uint64_t)(uintptr_t)&b0b;

        DeckMTL4WmtBatchReq w2 = {0};
        w2.segments_ptr = (uint64_t)(uintptr_t)s2;
        w2.segment_count = 6;
        w2.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        CHECK(deck_mtl4_execute_wmt_batch(q, &w2) == 1,
              "8b mode=%d failed reason=%u", mode, w2.out_fallback_reason);
        const uint64_t *pts = (const uint64_t *)[readTs contents];
        CHECK(pts[0] > 0 && pts[1] >= pts[0],
              "8b mode=%d private scaled timestamps invalid: (%llu,%llu)",
              mode, (unsigned long long)pts[0], (unsigned long long)pts[1]);
        uint32_t ctGot = *(const uint32_t *)[ctOut contents];
        uint32_t ctExp = 0xCAFE1234u ^ 0xBEEF5678u;
        CHECK(ctGot == ctExp,
              "8b mode=%d ct[0..1] clobbered after SCALE_NS! got=0x%08x exp=0x%08x", mode, ctGot, ctExp);

        /* 8e: Negative bounds & flag checks */
        DeckMTL4WmtTimestampSeg badTs = { DECK_MTL4_TS_SLOTS_PER_BATCH, 0u, 0u };
        DeckMTL4WmtSegment badS = {0};
        badS.kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP; badS.cmd_head_ptr = (uint64_t)(uintptr_t)&badTs;
        DeckMTL4WmtBatchReq badR = {0};
        badR.segments_ptr = (uint64_t)(uintptr_t)&badS; badR.segment_count = 1;
        CHECK(deck_mtl4_execute_wmt_batch(q, &badR) == 0 && badR.out_fallback_reason == DECK_MTL4_FB_INVALID_ARGS,
              "8e mode=%d local_idx=64 expected INVALID_ARGS got=%u", mode, badR.out_fallback_reason);

        DeckMTL4WmtResolveTsSeg badRes[4] = {
            { COMPAT_HANDLE(nsBuf), 0u, 60u, 5u, 0u, 0u },  /* start+count > 64 */
            { COMPAT_HANDLE(nsBuf), 4u, 0u,  2u, 0u, 0u },  /* unaligned offset */
            { COMPAT_HANDLE(nsBuf), 0u, 0u,  2u, 2u, 0u },  /* unknown flag bit */
            { 0u,                   0u, 0u,  2u, 0u, 0u },  /* NULL dst_buffer */
        };
        for (int bi = 0; bi < 4; bi++) {
            badS.kind = DECK_MTL4_WMT_SEG_RESOLVE_TIMESTAMPS; badS.cmd_head_ptr = (uint64_t)(uintptr_t)&badRes[bi];
            memset(&badR, 0, sizeof(badR));
            badR.segments_ptr = (uint64_t)(uintptr_t)&badS; badR.segment_count = 1;
            CHECK(deck_mtl4_execute_wmt_batch(q, &badR) == 0 && badR.out_fallback_reason == DECK_MTL4_FB_INVALID_ARGS,
                  "8e mode=%d badRes[%d] expected INVALID_ARGS got=%u", mode, bi, badR.out_fallback_reason);
        }
    }
    printf("  [PASS] 8a/8b/8e Raw vs SCALE_NS bit-exact (0 ns err), Private+Blit+ct[0..1] restore, neg bounds (direct & legacy)\n");

    /* 8c: 4 concurrent pipelined batches in flight (ROUND_ROBIN slots 0..3) verifying slot-isolated heap slicing */
    deck_mtl4_set_wmt_direct(1);
    {
        id<MTLBuffer> outTs[4];
        uint32_t itersArr[4] = { 256u, 512u, 1024u, 2048u };
        for (int k = 0; k < 4; k++) {
            outTs[k] = [dev newBufferWithLength:32 options:MTLResourceStorageModeShared];
            memset([outTs[k] contents], 0, 32);
            struct wmtcmd_compute_setpso c0 = {0}; struct wmtcmd_compute_setbuffer c1 = {0};
            struct wmtcmd_compute_setbytes c2 = {0}; struct wmtcmd_compute_dispatch c3 = {0};
            c0.type = WMTComputeCommandSetPSO; c0.pso = COMPAT_HANDLE(psoSpin); c0.threadgroup_size = (struct WMTSize){64,1,1}; c0.next.ptr = &c1;
            c1.type = WMTComputeCommandSetBuffer; c1.index = 0; c1.buffer = COMPAT_HANDLE(workBuf); c1.next.ptr = &c2;
            c2.type = WMTComputeCommandSetBytes; c2.index = 1; c2.bytes.ptr = &itersArr[k]; c2.length = 4; c2.next.ptr = &c3;
            c3.type = WMTComputeCommandDispatch; c3.size = (struct WMTSize){WORK_N / 64u, 1, 1};
            DeckMTL4WmtTimestampSeg ts0 = { 0u, 1u, 0u };
            DeckMTL4WmtTimestampSeg ts1 = { 1u, 1u, 0u };
            DeckMTL4WmtResolveTsSeg rNs = { COMPAT_HANDLE(outTs[k]), 0u, 0u, 2u, DECK_MTL4_TS_RESOLVE_FLAG_SCALE_NS, 0u };
            DeckMTL4WmtSegment segs[4];
            memset(segs, 0, sizeof(segs));
            segs[0].kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP;    segs[0].cmd_head_ptr = (uint64_t)(uintptr_t)&ts0;
            segs[1].kind = DECK_MTL4_WMT_SEG_COMPUTE;            segs[1].cmd_head_ptr = (uint64_t)(uintptr_t)&c0;
            segs[2].kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP;    segs[2].cmd_head_ptr = (uint64_t)(uintptr_t)&ts1;
            segs[3].kind = DECK_MTL4_WMT_SEG_RESOLVE_TIMESTAMPS; segs[3].cmd_head_ptr = (uint64_t)(uintptr_t)&rNs;
            DeckMTL4WmtBatchReq wreq = {0};
            wreq.segments_ptr = (uint64_t)(uintptr_t)segs; wreq.segment_count = 4;
            wreq.flags = DECK_MTL4_BATCH_FLAG_ROUND_ROBIN | DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY |
                         ((k == 3) ? DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE : 0u);
            CHECK(deck_mtl4_execute_wmt_batch(q, &wreq) == 1, "8c pipelined batch %d failed", k);
        }
        uint64_t prev_t1 = 0;
        for (int k = 0; k < 4; k++) {
            const uint64_t *p = (const uint64_t *)[outTs[k] contents];
            CHECK(p[0] > 0 && p[1] > p[0], "8c slot %d invalid ts (%llu,%llu)",
                  k, (unsigned long long)p[0], (unsigned long long)p[1]);
            if (prev_t1) CHECK(p[1] >= prev_t1, "8c slot %d non-monotonic (%llu < %llu)",
                               k, (unsigned long long)p[1], (unsigned long long)prev_t1);
            prev_t1 = p[1];
            COMPAT_RELEASE(outTs[k]);
        }
        printf("  [PASS] 8c 4-slot concurrent pipelined timestamps isolated (slot_idx*64+local_idx, monotonic)\n");
    }

    /* 8d: Prepared batch (op 61) + WMT timestamp write/resolve SCALE_NS */
    {
        memset([nsBuf contents], 0, 64);
        uint32_t spinIters = 512u;
        struct wmtcmd_compute_setpso c0 = {0}; struct wmtcmd_compute_setbuffer c1 = {0};
        struct wmtcmd_compute_setbytes c2 = {0}; struct wmtcmd_compute_dispatch c3 = {0};
        c0.type = WMTComputeCommandSetPSO; c0.pso = COMPAT_HANDLE(psoSpin); c0.threadgroup_size = (struct WMTSize){64,1,1}; c0.next.ptr = &c1;
        c1.type = WMTComputeCommandSetBuffer; c1.index = 0; c1.buffer = COMPAT_HANDLE(workBuf); c1.next.ptr = &c2;
        c2.type = WMTComputeCommandSetBytes; c2.index = 1; c2.bytes.ptr = &spinIters; c2.length = 4; c2.next.ptr = &c3;
        c3.type = WMTComputeCommandDispatch; c3.size = (struct WMTSize){WORK_N / 64u, 1, 1};
        DeckMTL4WmtTimestampSeg ts0 = { 0u, 1u, 0u };
        DeckMTL4WmtTimestampSeg ts1 = { 1u, 1u, 0u };
        DeckMTL4WmtResolveTsSeg rNs = { COMPAT_HANDLE(nsBuf), 0u, 0u, 2u, DECK_MTL4_TS_RESOLVE_FLAG_SCALE_NS, 0u };
        DeckMTL4WmtSegment segs[4];
        memset(segs, 0, sizeof(segs));
        segs[0].kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP;    segs[0].cmd_head_ptr = (uint64_t)(uintptr_t)&ts0;
        segs[1].kind = DECK_MTL4_WMT_SEG_COMPUTE;            segs[1].cmd_head_ptr = (uint64_t)(uintptr_t)&c0;
        segs[2].kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP;    segs[2].cmd_head_ptr = (uint64_t)(uintptr_t)&ts1;
        segs[3].kind = DECK_MTL4_WMT_SEG_RESOLVE_TIMESTAMPS; segs[3].cmd_head_ptr = (uint64_t)(uintptr_t)&rNs;
        DeckMTL4WmtBatchReq preq = {0};
        preq.segments_ptr = (uint64_t)(uintptr_t)segs; preq.segment_count = 4;
        preq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY;
        uint32_t tok = deck_mtl4_prepare_wmt_batch(q, &preq);
        CHECK(tok != 0u, "8d prepare_wmt_batch with timestamps failed reason=%u", preq.out_fallback_reason);
        DeckMTL4CommitPreparedReq creq = {0};
        creq.prepared_token = tok;
        CHECK(deck_mtl4_commit_prepared(q, &creq) == 1, "8d commit_prepared failed");
        CHECK(deck_mtl4_queue_wait_idle(q, 5000) == 1, "8d wait_idle failed");
        const uint64_t *p = (const uint64_t *)[nsBuf contents];
        CHECK(p[0] > 0 && p[1] > p[0], "8d prepared timestamps invalid (%llu,%llu)",
              (unsigned long long)p[0], (unsigned long long)p[1]);
        printf("  [PASS] 8d op 61 prepare+commit with WMT timestamps + SCALE_NS exact\n");
    }

    /* 8f: 1536-buffer WMT Direct AUTO_RESIDENCY (fused hcache flags&4u + class IMPs) + isolated single-op Blit fast-skip */
    {
        const uint32_t N = 1536u;
        NSMutableArray<id<MTLBuffer>> *bufs = [[NSMutableArray alloc] initWithCapacity:N];
        for (uint32_t i = 0; i < N; i++) {
            id<MTLBuffer> b = [dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
            *(uint32_t *)[b contents] = 0x20000000u + i * 13u;
            [bufs addObject:b];
            COMPAT_RELEASE(b);
        }
        id<MTLBuffer> privOut = [dev newBufferWithLength:(NSUInteger)N * 4u options:MTLResourceStorageModePrivate];
        id<MTLBuffer> readOut = [dev newBufferWithLength:(NSUInteger)N * 4u options:MTLResourceStorageModeShared];
        memset([readOut contents], 0, (size_t)N * 4u);

        /* Allocate WMT compute chain for 1536 x 2 passes */
        struct wmtcmd_compute_setpso cpsoCmd = {0};
        struct wmtcmd_compute_setbuffer outCmd = {0};
        struct wmtcmd_compute_setbuffer *inCmds = (struct wmtcmd_compute_setbuffer *)calloc(N * 2u, sizeof(*inCmds));
        struct wmtcmd_compute_setbytes  *idxCmds = (struct wmtcmd_compute_setbytes *)calloc(N * 2u, sizeof(*idxCmds));
        struct wmtcmd_compute_dispatch  *dspCmds = (struct wmtcmd_compute_dispatch *)calloc(N * 2u, sizeof(*dspCmds));
        uint32_t *idxVals = (uint32_t *)calloc(N, sizeof(uint32_t));
        CHECK(inCmds && idxCmds && dspCmds && idxVals, "8f alloc chain failed");

        cpsoCmd.type = WMTComputeCommandSetPSO; cpsoCmd.pso = COMPAT_HANDLE(psoRead);
        cpsoCmd.threadgroup_size = (struct WMTSize){1,1,1}; cpsoCmd.next.ptr = &outCmd;
        outCmd.type = WMTComputeCommandSetBuffer; outCmd.index = 1; outCmd.buffer = COMPAT_HANDLE(privOut);
        outCmd.next.ptr = &inCmds[0];
        for (uint32_t i = 0; i < N; i++) idxVals[i] = i;
        for (uint32_t pass = 0; pass < 2u; pass++) {
            for (uint32_t i = 0; i < N; i++) {
                uint32_t k = pass * N + i;
                inCmds[k].type = WMTComputeCommandSetBuffer; inCmds[k].index = 0;
                inCmds[k].buffer = COMPAT_HANDLE(bufs[i]); inCmds[k].next.ptr = &idxCmds[k];
                idxCmds[k].type = WMTComputeCommandSetBytes; idxCmds[k].index = 2;
                idxCmds[k].bytes.ptr = &idxVals[i]; idxCmds[k].length = 4u; idxCmds[k].next.ptr = &dspCmds[k];
                dspCmds[k].type = WMTComputeCommandDispatch; dspCmds[k].size = (struct WMTSize){1,1,1};
                dspCmds[k].next.ptr = (k + 1u < N * 2u) ? (void *)&inCmds[k + 1u] : NULL;
            }
        }
        /* Trailing isolated single-op Blit segment exercises BlitTrack fast-skip (with DISPATCH->BLIT barrier) */
        struct wmtcmd_blit_copy_from_buffer_to_buffer cpOut = {0};
        cpOut.type = WMTBlitCommandCopyFromBufferToBuffer;
        cpOut.src = COMPAT_HANDLE(privOut); cpOut.dst = COMPAT_HANDLE(readOut); cpOut.copy_length = (uint64_t)N * 4u;

        DeckMTL4WmtSegment segs[2];
        memset(segs, 0, sizeof(segs));
        segs[0].kind = DECK_MTL4_WMT_SEG_COMPUTE; segs[0].cmd_head_ptr = (uint64_t)(uintptr_t)&cpsoCmd;
        segs[1].kind = DECK_MTL4_WMT_SEG_BLIT;    segs[1].cmd_head_ptr = (uint64_t)(uintptr_t)&cpOut;

        DeckMTL4WmtBatchReq wreq = {0};
        wreq.segments_ptr = (uint64_t)(uintptr_t)segs; wreq.segment_count = 2;
        wreq.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        int ok = deck_mtl4_execute_wmt_batch(q, &wreq);
        free(inCmds); free(idxCmds); free(dspCmds); free(idxVals);
        CHECK(ok == 1, "8f 1536-buf WMT direct auto-res failed reason=%u", wreq.out_fallback_reason);

        const uint32_t *got = (const uint32_t *)[readOut contents];
        for (uint32_t i = 0; i < N; i++) {
            uint32_t exp = (0x20000000u + i * 13u) ^ 0x5A5A0000u;
            CHECK(got[i] == exp, "8f buf %u mismatch got=0x%08x exp=0x%08x", i, got[i], exp);
        }
        COMPAT_RELEASE(privOut); COMPAT_RELEASE(readOut); COMPAT_RELEASE(bufs);
        printf("  [PASS] 8f 1536-buf WMT Direct AUTO_RESIDENCY (fused hcache flags&4u) + BlitTrack fast-skip: 0 mismatches\n");
    }

    /* 8g: Audit regression — Legacy WMT_DIRECT=0 Batch1-Render -> Batch2-[RESOLVE_TIMESTAMPS(flags=0) -> Compute]
     *     MUST preserve prev_stages (STAGE_ALL) across RESOLVE_TIMESTAMPS so Batch 2 Compute waits for Batch 1 Render! */
    {
        NSString *rSrc =
            @"#include <metal_stdlib>\n"
            @"using namespace metal;\n"
            @"struct VOut { float4 pos [[position]]; };\n"
            @"vertex VOut vs_8g(uint vid [[vertex_id]]) {\n"
            @"    float2 p[3] = { float2(-1,-1), float2(3,-1), float2(-1,3) };\n"
            @"    VOut o; o.pos = float4(p[vid], 0, 1); return o;\n"
            @"}\n"
            @"fragment float4 fs_8g(constant float4 &c [[buffer(0)]]) { return c; }\n"
            @"kernel void read_rt_8g(texture2d<float, access::read> t [[texture(0)]],\n"
            @"                       device float4 *out [[buffer(0)]],\n"
            @"                       uint tid [[thread_position_in_grid]]) {\n"
            @"    if (tid == 0) out[0] = t.read(uint2(32, 32));\n"
            @"}\n";
        NSError *rErr = nil;
        id<MTLLibrary> rLib = [dev newLibraryWithSource:rSrc options:nil error:&rErr];
        id<MTLFunction> rFv = [rLib newFunctionWithName:@"vs_8g"];
        id<MTLFunction> rFf = [rLib newFunctionWithName:@"fs_8g"];
        id<MTLFunction> rFk = [rLib newFunctionWithName:@"read_rt_8g"];
        MTLRenderPipelineDescriptor *rRpd = [[MTLRenderPipelineDescriptor alloc] init];
        rRpd.vertexFunction = rFv; rRpd.fragmentFunction = rFf;
        rRpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
        id<MTLRenderPipelineState> rPso = [dev newRenderPipelineStateWithDescriptor:rRpd error:&rErr];
        id<MTLComputePipelineState> cPso = [dev newComputePipelineStateWithFunction:rFk error:&rErr];
        COMPAT_RELEASE(rRpd); COMPAT_RELEASE(rFv); COMPAT_RELEASE(rFf); COMPAT_RELEASE(rFk); COMPAT_RELEASE(rLib);
        CHECK(rPso && cPso, "8g PSOs failed");

        MTLTextureDescriptor *rTd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
                                                                                       width:64 height:64 mipmapped:NO];
        rTd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        rTd.storageMode = MTLStorageModePrivate;
        id<MTLTexture> rt8g = [dev newTextureWithDescriptor:rTd];
        id<MTLBuffer> out8g = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];

        deck_mtl4_set_wmt_direct(0);
        deck_mtl4_set_barrier_narrow(1);
        for (uint32_t it = 0; it < 16u; it++) {
            float col[4] = { (float)(it + 1u) * 0.125f, 0.5f, 0.25f, 1.0f };
            memset([out8g contents], 0, 64);

            /* Batch 1: Render writes rt8g + writes timestamp 0 (no wait!) */
            struct WMTRenderPassInfo rpi = {0};
            rpi.colors[0].texture = COMPAT_HANDLE(rt8g);
            rpi.colors[0].load_action = (enum WMTLoadAction)MTLLoadActionClear;
            rpi.colors[0].store_action = (enum WMTStoreAction)MTLStoreActionStore;
            struct wmtcmd_render_setpso rs0 = {0};
            struct wmtcmd_render_setbytes rs1 = {0};
            struct wmtcmd_render_draw rs2 = {0};
            rs0.type = WMTRenderCommandSetPSO; rs0.pso = COMPAT_HANDLE(rPso); rs0.next.ptr = &rs1;
            rs1.type = WMTRenderCommandSetFragmentBytes; rs1.index = 0; rs1.bytes.ptr = col; rs1.length = sizeof(col); rs1.next.ptr = &rs2;
            rs2.type = WMTRenderCommandDraw; rs2.primitive_type = (enum WMTPrimitiveType)MTLPrimitiveTypeTriangle;
            rs2.vertex_count = 3; rs2.instance_count = 1;
            DeckMTL4WmtTimestampSeg ts0 = { 0u, 1u, 0u };
            DeckMTL4WmtSegment s1[2];
            memset(s1, 0, sizeof(s1));
            s1[0].kind = DECK_MTL4_WMT_SEG_RENDER;          s1[0].render_pass_ptr = (uint64_t)(uintptr_t)&rpi; s1[0].cmd_head_ptr = (uint64_t)(uintptr_t)&rs0;
            s1[1].kind = DECK_MTL4_WMT_SEG_WRITE_TIMESTAMP; s1[1].cmd_head_ptr = (uint64_t)(uintptr_t)&ts0;
            DeckMTL4WmtBatchReq w1 = {0};
            w1.segments_ptr = (uint64_t)(uintptr_t)s1; w1.segment_count = 2;
            w1.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY;
            CHECK(deck_mtl4_execute_wmt_batch(q, &w1) == 1, "8g B1 iter=%u failed", it);

            /* Batch 2: seg[0]=RESOLVE_TIMESTAMPS(flags=0) -> seg[1]=COMPUTE reading rt8g!
             * Also include BARRIER -> RESOLVE_TIMESTAMPS lookahead coverage on odd iters. */
            DeckMTL4WmtResolveTsSeg rRaw = { COMPAT_HANDLE(rawBuf), 0u, 0u, 1u, 0u, 0u };
            struct wmtcmd_compute_setpso cs0 = {0};
            struct wmtcmd_compute_settexture cs1 = {0};
            struct wmtcmd_compute_setbuffer cs2 = {0};
            struct wmtcmd_compute_dispatch cs3 = {0};
            cs0.type = WMTComputeCommandSetPSO; cs0.pso = COMPAT_HANDLE(cPso); cs0.threadgroup_size = (struct WMTSize){1,1,1}; cs0.next.ptr = &cs1;
            cs1.type = WMTComputeCommandSetTexture; cs1.index = 0; cs1.texture = COMPAT_HANDLE(rt8g); cs1.next.ptr = &cs2;
            cs2.type = WMTComputeCommandSetBuffer; cs2.index = 0; cs2.buffer = COMPAT_HANDLE(out8g); cs2.next.ptr = &cs3;
            cs3.type = WMTComputeCommandDispatch; cs3.size = (struct WMTSize){1,1,1};
            DeckMTL4WmtSegment s2[2];
            memset(s2, 0, sizeof(s2));
            s2[0].kind = DECK_MTL4_WMT_SEG_RESOLVE_TIMESTAMPS; s2[0].cmd_head_ptr = (uint64_t)(uintptr_t)&rRaw;
            s2[1].kind = DECK_MTL4_WMT_SEG_COMPUTE;            s2[1].cmd_head_ptr = (uint64_t)(uintptr_t)&cs0;
            DeckMTL4WmtBatchReq w2 = {0};
            w2.segments_ptr = (uint64_t)(uintptr_t)s2; w2.segment_count = 2;
            w2.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            CHECK(deck_mtl4_execute_wmt_batch(q, &w2) == 1, "8g B2 iter=%u failed", it);

            const float *got = (const float *)[out8g contents];
            CHECK(fabsf(got[0] - col[0]) < 1e-4f && fabsf(got[1] - 0.5f) < 1e-4f,
                  "8g stale read iter=%u got=(%.4f,%.4f) exp=(%.4f,0.5000)", it, got[0], got[1], col[0]);
        }
        /* Also test intra-batch WMT_DIRECT=0 COMPUTE -> BARRIER -> RESOLVE_TIMESTAMPS -> COMPUTE */
        {
            struct wmtcmd_compute_setpso cs0 = {0};
            struct wmtcmd_compute_settexture cs1 = {0};
            struct wmtcmd_compute_setbuffer cs2 = {0};
            struct wmtcmd_compute_dispatch cs3 = {0};
            cs0.type = WMTComputeCommandSetPSO; cs0.pso = COMPAT_HANDLE(cPso); cs0.threadgroup_size = (struct WMTSize){1,1,1}; cs0.next.ptr = &cs1;
            cs1.type = WMTComputeCommandSetTexture; cs1.index = 0; cs1.texture = COMPAT_HANDLE(rt8g); cs1.next.ptr = &cs2;
            cs2.type = WMTComputeCommandSetBuffer; cs2.index = 0; cs2.buffer = COMPAT_HANDLE(out8g); cs2.next.ptr = &cs3;
            cs3.type = WMTComputeCommandDispatch; cs3.size = (struct WMTSize){1,1,1};
            DeckMTL4WmtResolveTsSeg rRaw = { COMPAT_HANDLE(rawBuf), 0u, 0u, 1u, 0u, 0u };
            DeckMTL4WmtSegment s3[4];
            memset(s3, 0, sizeof(s3));
            s3[0].kind = DECK_MTL4_WMT_SEG_COMPUTE;            s3[0].cmd_head_ptr = (uint64_t)(uintptr_t)&cs0;
            s3[1].kind = DECK_MTL4_WMT_SEG_BARRIER;
            s3[2].kind = DECK_MTL4_WMT_SEG_RESOLVE_TIMESTAMPS; s3[2].cmd_head_ptr = (uint64_t)(uintptr_t)&rRaw;
            s3[3].kind = DECK_MTL4_WMT_SEG_COMPUTE;            s3[3].cmd_head_ptr = (uint64_t)(uintptr_t)&cs0;
            DeckMTL4WmtBatchReq w3 = {0};
            w3.segments_ptr = (uint64_t)(uintptr_t)s3; w3.segment_count = 4;
            w3.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            CHECK(deck_mtl4_execute_wmt_batch(q, &w3) == 1, "8g BARRIER->RESOLVE_TIMESTAMPS failed");
        }
        deck_mtl4_set_barrier_narrow(-1);
        COMPAT_RELEASE(rt8g); COMPAT_RELEASE(out8g); COMPAT_RELEASE(rPso); COMPAT_RELEASE(cPso);
        printf("  [PASS] 8g legacy WMT_DIRECT=0 Render->RESOLVE_TIMESTAMPS(flags=0)->Compute + BARRIER lookahead: 16/16 exact\n");
    }

    deck_mtl4_set_wmt_direct(-1);
    COMPAT_RELEASE(workBuf); COMPAT_RELEASE(rawBuf); COMPAT_RELEASE(nsBuf);
    COMPAT_RELEASE(privTs); COMPAT_RELEASE(readTs);
    COMPAT_RELEASE(ctBuf0); COMPAT_RELEASE(ctBuf1); COMPAT_RELEASE(ctOut);
    COMPAT_RELEASE(psoSpin); COMPAT_RELEASE(psoChk); COMPAT_RELEASE(psoRead);
    g_pass++;
    return 1;
}
#endif

int main(void) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) {
            fprintf(stderr, "[SKIP] No Metal device available\n");
            return 0;
        }
        printf("Device: %s\n", dev.name.UTF8String);
        if (!deck_mtl4_available(dev)) {
            printf("[SKIP] Metal 4 not available on this device\n");
            COMPAT_RELEASE(dev);
            return 0;
        }
        deck_mtl4_set_override_mode(DECK_MTL4_MODE_ON);
        DeckMTL4Queue *q = deck_mtl4_queue_create(dev, nil, 0, 0);
        if (!q) {
            fprintf(stderr, "[FAIL] deck_mtl4_queue_create failed\n");
            COMPAT_RELEASE(dev);
            return 1;
        }

        test_caps_and_hcache_1536(dev, q);
        test_object_mesh_shaders(dev, q);
        test_fx_temporal_v2_subrect(dev, q);
        test_counter_heap_timestamps(dev, q);
#if defined(DECK_MTL4_ENABLE_WMT_TRANSLATOR)
        test_wmt_direct_and_barrier_narrowing(dev, q);
#endif
        test_m3_lazy_slots_and_f0_opt(dev);
        test_m3_mesh_pipeline_archive(dev, q);
#if defined(DECK_MTL4_ENABLE_WMT_TRANSLATOR)
        test_m3_wmt_timestamps_and_scale_ns(dev, q);
#endif

        deck_mtl4_queue_drain_feedback(q, 5000, 2000);
        DeckMTL4FeedbackQuery fb;
        memset(&fb, 0, sizeof(fb));
        deck_mtl4_queue_get_feedback(q, &fb);
        printf("=== Summary: pass=%d fail=%d completed=%llu gpu_err=%llu faulted=%u ===\n",
               g_pass, g_fail,
               (unsigned long long)fb.batches_completed,
               (unsigned long long)fb.batches_gpu_errors,
               fb.faulted);
        if (fb.batches_gpu_errors != 0 || fb.faulted != 0) {
            fprintf(stderr, "[FAIL] Queue recorded GPU errors or faulted state!\n");
            g_fail++;
        }

        deck_mtl4_queue_destroy(q);
        deck_mtl4_set_override_mode(-1);
        COMPAT_RELEASE(dev);
    }
    return g_fail == 0 ? 0 : 1;
}
