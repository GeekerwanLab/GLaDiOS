/* SPDX-License-Identifier: GPL-3.0-only
 * Native Metal 4 backend correctness & benchmark suite for GLaDiOS.
 * Runs on Apple Silicon macOS 26/27+ (with MTL_DEBUG_LAYER=1 for full API validation).
 *
 * Correctness coverage:
 *   1. Device capability probe & MADEIRA_MTL4 (0 / 1 / auto) switch
 *   2. Multi-pass Render -> Compute -> intra-encoder barrier (no split) ->
 *      Compute -> Render -> Readback, byte-exact match against Metal 3
 *   3. Unified Compute+Blit copy/fill/mipmap in one MTL4ComputeCommandEncoder,
 *      byte-exact match against Metal 3 MTLBlitCommandEncoder
 *   4. MTL4CommandAllocator 16-slot ring reuse across 64 frames + cross-queue
 *      MTLSharedEvent synchronization (zero leak, zero validation error)
 *   5. MTL4ArgumentTable buffer/offset/setBytes/texture/sampler snapshot semantics
 *   6. Graceful fallback on unsupported op / force flag / out-of-range bind /
 *      MTLStoreActionUnknown without corrupting queue state
 *
 * Performance benchmarks (Metal 3 baseline vs DeckMetal4Backend):
 *   B1. 16,000 draws switching 16 genuinely distinct blend/writeMask PSOs (d & 15)
 *   B2. 64 interleaved Render+Compute/Blit passes/frame (64 MTL3 fenced encoders
 *       vs 32 coalesced MTL4 encoders with unified stage barriers)
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define DECK_MTL4_ENABLE_METALFX 1
#include "DeckMetal4Backend.h"

static NSString *const kTestShaders = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"\n"
"struct VSOut {\n"
"    float4 pos [[position]];\n"
"    float2 uv;\n"
"    float4 color;\n"
"};\n"
"\n"
"struct Vert {\n"
"    float2 pos;\n"
"    float2 uv;\n"
"};\n"
"\n"
"struct DrawParams {\n"
"    float4 tint;\n"
"    float4 offset_scale;\n"
"};\n"
"\n"
"vertex VSOut vs_quad(uint vid [[vertex_id]],\n"
"                     uint iid [[instance_id]],\n"
"                     constant Vert *verts [[buffer(0)]],\n"
"                     constant DrawParams &prm [[buffer(1)]]) {\n"
"    VSOut o;\n"
"    float2 p = verts[vid].pos * prm.offset_scale.zw + prm.offset_scale.xy;\n"
"    p.x += float(iid) * 0.05f;\n"
"    o.pos = float4(p, 0.0f, 1.0f);\n"
"    o.uv = verts[vid].uv;\n"
"    o.color = prm.tint + float4(float(iid) * 0.08f, float(iid) * 0.04f, 0.0f, 0.0f);\n"
"    return o;\n"
"}\n"
"\n"
"fragment float4 fs_sampled(VSOut in [[stage_in]],\n"
"                           texture2d<float> tex [[texture(0)]],\n"
"                           sampler smp [[sampler(0)]],\n"
"                           constant float4 &modColor [[buffer(0)]]) {\n"
"    float4 s = tex.sample(smp, in.uv);\n"
"    return clamp(s * in.color * modColor, 0.0f, 1.0f);\n"
"}\n"
"\n"
"fragment float4 fs_solid(VSOut in [[stage_in]],\n"
"                         constant float4 &modColor [[buffer(0)]]) {\n"
"    return clamp(float4(in.uv.x, in.uv.y, 0.5f, 1.0f) * in.color * modColor, 0.0f, 1.0f);\n"
"}\n"
"\n"
"vertex float4 vs_bench(uint vid [[vertex_id]],\n"
"                       constant float4 *verts [[buffer(0)]],\n"
"                       constant float4 &xform [[buffer(1)]]) {\n"
"    float2 p = verts[vid].xy * xform.zw + xform.xy;\n"
"    return float4(p, 0.0f, 1.0f);\n"
"}\n"
"\n"
"fragment float4 fs_bench(float4 pos [[position]],\n"
"                         constant float4 &col [[buffer(0)]]) {\n"
"    return col;\n"
"}\n"
"\n"
"kernel void cs_pass1(texture2d<float, access::read> inTex [[texture(0)]],\n"
"                     texture2d<float, access::write> outTex [[texture(1)]],\n"
"                     constant float4 &params [[buffer(0)]],\n"
"                     uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x < outTex.get_width() && gid.y < outTex.get_height()) {\n"
"        float4 c = inTex.read(gid);\n"
"        float4 r = clamp(float4(c.b * params.x + params.w,\n"
"                                c.r * params.y + 0.05f,\n"
"                                c.g * params.z + 0.10f,\n"
"                                1.0f), 0.0f, 1.0f);\n"
"        outTex.write(r, gid);\n"
"    }\n"
"}\n"
"\n"
"kernel void cs_pass2(texture2d<float, access::read> inTex [[texture(0)]],\n"
"                     texture2d<float, access::write> outTex [[texture(1)]],\n"
"                     constant float4 &weights [[buffer(0)]],\n"
"                     uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x < outTex.get_width() && gid.y < outTex.get_height()) {\n"
"        uint2 nb = uint2((gid.x + 1u) % inTex.get_width(), gid.y);\n"
"        float4 a = inTex.read(gid);\n"
"        float4 b = inTex.read(nb);\n"
"        float4 out = clamp(a * weights.x + b * weights.y + float4(weights.z, weights.w, 0.02f, 1.0f), 0.0f, 1.0f);\n"
"        out.a = 1.0f;\n"
"        outTex.write(out, gid);\n"
"    }\n"
"}\n"
"\n"
"kernel void cs_tex_to_buf(texture2d<float, access::read> inTex [[texture(0)]],\n"
"                          device float4 *outBuf [[buffer(0)]],\n"
"                          constant uint4 &dims [[buffer(1)]],\n"
"                          uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x < dims.x && gid.y < dims.y) {\n"
"        float4 c = inTex.read(gid);\n"
"        outBuf[gid.y * dims.x + gid.x] = clamp(c * 0.875f + float4(0.0625f, 0.03125f, 0.015625f, 1.0f), 0.0f, 1.0f);\n"
"    }\n"
"}\n"
"\n"
"kernel void cs_buf_to_tex(device const float4 *inBuf [[buffer(0)]],\n"
"                          texture2d<float, access::write> outTex [[texture(1)]],\n"
"                          constant uint4 &dims [[buffer(1)]],\n"
"                          uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x < dims.x && gid.y < dims.y) {\n"
"        uint idx = gid.y * dims.x + gid.x;\n"
"        uint idx2 = gid.y * dims.x + ((gid.x + 1u) % dims.x);\n"
"        float4 v = 0.75f * inBuf[idx] + 0.25f * inBuf[idx2];\n"
"        v.a = 1.0f;\n"
"        outTex.write(clamp(v, 0.0f, 1.0f), gid);\n"
"    }\n"
"}\n"
"\n"
"kernel void cs_frame_stamp(texture2d<float, access::read> inTex [[texture(0)]],\n"
"                           device uint32_t *outWords [[buffer(0)]],\n"
"                           constant uint4 &info [[buffer(1)]],\n"
"                           uint gid [[thread_position_in_grid]]) {\n"
"    if (gid < 16u) {\n"
"        float4 c = inTex.read(uint2(gid, gid));\n"
"        uint32_t r = (uint32_t)rint(c.r * 255.0f);\n"
"        uint32_t g = (uint32_t)rint(c.g * 255.0f);\n"
"        outWords[gid] = (info.x * 1000u) + (r * 3u) + g + gid;\n"
"    }\n"
"}\n"
"\n"
"/* GPU-driven indirect argument generator (Test 7 & Bench 3) */\n"
"kernel void cs_build_indirect(device uint32_t *argsBuf [[buffer(0)]],\n"
"                              constant uint4 &cfg [[buffer(1)]],\n"
"                              uint gid [[thread_position_in_grid]]) {\n"
"    /* Layout (uint32 indices):\n"
"     *   [0..3]   drawPrimitives indirect (vertexCount, instanceCount, vertexStart, baseInstance)\n"
"     *   [16..20] drawIndexedPrimitives indirect (indexCount, instanceCount, indexStart, baseVertex, baseInstance)\n"
"     *   [32..34] dispatchThreadgroups indirect (gx, gy, gz)\n"
"     */\n"
"    if (gid == 0u) {\n"
"        argsBuf[0] = 6u;     /* vertexCount */\n"
"        argsBuf[1] = cfg.x;  /* instanceCount */\n"
"        argsBuf[2] = 0u;     /* vertexStart */\n"
"        argsBuf[3] = 0u;     /* baseInstance */\n"
"        argsBuf[16] = 6u;    /* indexCount */\n"
"        argsBuf[17] = cfg.y; /* instanceCount */\n"
"        argsBuf[18] = 0u;    /* indexStart */\n"
"        argsBuf[19] = 2u;    /* baseVertex */\n"
"        argsBuf[20] = 1u;    /* baseInstance */\n"
"        argsBuf[32] = cfg.z; /* gx */\n"
"        argsBuf[33] = cfg.w; /* gy */\n"
"        argsBuf[34] = 1u;    /* gz */\n"
"    }\n"
"}\n"
"\n"
"kernel void cs_ind_accumulate(device uint32_t *outBuf [[buffer(0)]],\n"
"                              constant uint4 &salt [[buffer(1)]],\n"
"                              uint2 gid [[thread_position_in_grid]],\n"
"                              uint2 tgid [[threadgroup_position_in_grid]]) {\n"
"    uint idx = gid.y * 64u + gid.x;\n"
"    if (idx < 2048u) {\n"
"        outBuf[idx] = (gid.x * 37u) ^ (gid.y * 131u) ^ (tgid.x * 17u + tgid.y * 29u) ^ salt.x;\n"
"    }\n"
"}\n"
"\n"
"struct DepthQuadParams {\n"
"    float4 rect; /* x0, y0, x1, y1 in NDC */\n"
"    float4 color_z; /* rgb, z */\n"
"};\n"
"\n"
"vertex float4 vs_depth_quad(uint vid [[vertex_id]],\n"
"                            constant DepthQuadParams &p [[buffer(0)]]) {\n"
"    const float2 corners[6] = {\n"
"        float2(0.0f, 0.0f), float2(1.0f, 0.0f), float2(1.0f, 1.0f),\n"
"        float2(0.0f, 0.0f), float2(1.0f, 1.0f), float2(0.0f, 1.0f)\n"
"    };\n"
"    float2 c = corners[vid];\n"
"    float x = mix(p.rect.x, p.rect.z, c.x);\n"
"    float y = mix(p.rect.y, p.rect.w, c.y);\n"
"    return float4(x, y, p.color_z.w, 1.0f);\n"
"}\n"
"\n"
"fragment float4 fs_depth_quad(float4 pos [[position]],\n"
"                              constant DepthQuadParams &p [[buffer(0)]]) {\n"
"    return float4(p.color_z.xyz, 1.0f);\n"
"}\n"
"\n"
"vertex float4 vs_rect_clear(uint vid [[vertex_id]]) {\n"
"    const float2 pos[3] = { float2(-1.0f, -1.0f), float2(3.0f, -1.0f), float2(-1.0f, 3.0f) };\n"
"    return float4(pos[vid], 0.0f, 1.0f);\n"
"}\n"
"\n"
"fragment float4 fs_rect_clear(constant float4 &col [[buffer(0)]]) {\n"
"    return col;\n"
"}\n"
"\n"
"vertex float4 vs_msaa_tri(uint vid [[vertex_id]],\n"
"                          constant float4 *verts [[buffer(0)]]) {\n"
"    return verts[vid];\n"
"}\n"
"\n"
"fragment float4 fs_msaa_tri(constant float4 &col [[buffer(0)]]) {\n"
"    return col;\n"
"}\n";

typedef struct TestVert {
    float x, y, u, v;
} TestVert;

typedef struct TestDrawParams {
    float tint[4];
    float offset_scale[4];
} TestDrawParams;

static int cmp_double(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static id<MTLTexture> make_tex2d(id<MTLDevice> dev, NSUInteger w, NSUInteger h,
                                 MTLPixelFormat pf, NSUInteger mips,
                                 MTLStorageMode storage, MTLTextureUsage usage) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pf width:w height:h mipmapped:(mips > 1)];
    td.mipmapLevelCount = mips;
    td.storageMode = storage;
    td.usage = usage;
    id<MTLTexture> t = [dev newTextureWithDescriptor:td];
    assert(t);
    return t;
}

static id<MTLSamplerState> make_sampler(id<MTLDevice> dev, MTLSamplerMinMagFilter filter) {
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.minFilter = filter;
    sd.magFilter = filter;
    sd.sAddressMode = MTLSamplerAddressModeRepeat;
    sd.tAddressMode = MTLSamplerAddressModeRepeat;
    sd.supportArgumentBuffers = YES;
    id<MTLSamplerState> s = [dev newSamplerStateWithDescriptor:sd];
    assert(s);
    assert(s.gpuResourceID._impl != 0);
    return s;
}

static id<MTLRenderPipelineState> make_rpso(id<MTLDevice> dev, id<MTLLibrary> lib,
                                            NSString *vs, NSString *fs,
                                            MTLPixelFormat pf, BOOL blend,
                                            MTLBlendOperation op,
                                            MTLBlendFactor srcF, MTLBlendFactor dstF,
                                            MTLColorWriteMask mask) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:vs];
    d.fragmentFunction = [lib newFunctionWithName:fs];
    assert(d.vertexFunction && d.fragmentFunction);
    d.colorAttachments[0].pixelFormat = pf;
    d.colorAttachments[0].blendingEnabled = blend;
    d.colorAttachments[0].rgbBlendOperation = op;
    d.colorAttachments[0].alphaBlendOperation = op;
    d.colorAttachments[0].sourceRGBBlendFactor = srcF;
    d.colorAttachments[0].destinationRGBBlendFactor = dstF;
    d.colorAttachments[0].sourceAlphaBlendFactor = srcF;
    d.colorAttachments[0].destinationAlphaBlendFactor = dstF;
    d.colorAttachments[0].writeMask = mask;
    NSError *err = nil;
    id<MTLRenderPipelineState> pso = [dev newRenderPipelineStateWithDescriptor:d error:&err];
    if (!pso) { NSLog(@"PSO error: %@", err); abort(); }
    return pso;
}

static id<MTLComputePipelineState> make_cpso(id<MTLDevice> dev, id<MTLLibrary> lib, NSString *fn) {
    NSError *err = nil;
    id<MTLFunction> f = [lib newFunctionWithName:fn];
    assert(f);
    id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithFunction:f error:&err];
    if (!pso) { NSLog(@"Compute PSO error: %@", err); abort(); }
    return pso;
}

static void finish_mtl3(id<MTLCommandBuffer> cb) {
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted) {
        NSLog(@"Metal 3 CB failed: %@", cb.error);
        abort();
    }
}

static uint64_t checksum_bytes(const uint8_t *p, size_t n) {
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; i < n; i++) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

/* =========================================================================
 * TEST 1: Device capability detection & MADEIRA_MTL4 switch
 * ========================================================================= */
static void test1_caps_and_switch(id<MTLDevice> dev) {
    printf("[Test 1] Capability detection & MADEIRA_MTL4 switch...\n");
    assert(deck_mtl4_available(dev) == 1);

    /* Wave 13: default opt-in OFF when override=-1 and MADEIRA_MTL4 unset/unrecognized. */
    unsetenv("MADEIRA_MTL4");
    deck_mtl4_set_override_mode(-1);
    assert(deck_mtl4_effective_mode(-1) == DECK_MTL4_MODE_OFF);
    assert(deck_mtl4_should_enable(dev, -1) == 0);
    setenv("MADEIRA_MTL4", "unrecognized_mode", 1);
    assert(deck_mtl4_effective_mode(DECK_MTL4_MODE_AUTO) == DECK_MTL4_MODE_OFF);
    unsetenv("MADEIRA_MTL4");

    DeckMTL4Caps caps;
    deck_mtl4_set_override_mode(DECK_MTL4_MODE_OFF);
    deck_mtl4_query_caps(dev, DECK_MTL4_MODE_ON, &caps);
    assert(caps.available == 1);
    assert(caps.effective_mode == DECK_MTL4_MODE_OFF);
    assert(caps.enabled == 0);
    assert(deck_mtl4_should_enable(dev, DECK_MTL4_MODE_ON) == 0);

    deck_mtl4_set_override_mode(DECK_MTL4_MODE_ON);
    deck_mtl4_query_caps(dev, DECK_MTL4_MODE_OFF, &caps);
    assert(caps.available == 1);
    assert(caps.effective_mode == DECK_MTL4_MODE_ON);
    assert(caps.enabled == 1);
    assert(caps.allocator_pool_size == DECK_MTL4_ALLOCATOR_SLOTS);
    assert(caps.max_arg_buffers == DECK_MTL4_MAX_ARG_BUFFERS);
    assert(caps.max_arg_textures == DECK_MTL4_MAX_ARG_TEXTURES);
    assert(caps.max_arg_samplers == DECK_MTL4_MAX_ARG_SAMPLERS);
    assert((caps.feature_flags & DECK_MTL4_FEAT_UNIFIED_BARRIER) != 0);
    assert((caps.feature_flags & DECK_MTL4_FEAT_UNIFIED_COMPUTE_BLIT) != 0);

    deck_mtl4_set_override_mode(DECK_MTL4_MODE_AUTO);
    deck_mtl4_query_caps(dev, DECK_MTL4_MODE_AUTO, &caps);
    assert(caps.enabled == 1);

    /* Verify execute_batch refuses cleanly when mode=OFF */
    DeckMTL4Queue *q = deck_mtl4_queue_create(dev, nil, 16, 0);
    assert(q != NULL);
    deck_mtl4_set_override_mode(DECK_MTL4_MODE_OFF);
    uint8_t dummy[16] = {0};
    DeckMTL4CmdHeader *dh = (DeckMTL4CmdHeader *)dummy;
    dh->op = DECK_MTL4_OP_NOP; dh->size = 8;
    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)dummy;
    req.cmds_bytes = 8;
    assert(deck_mtl4_execute_batch(q, &req) == 0);
    assert(req.out_fallback_reason == DECK_MTL4_FB_DISABLED);

    deck_mtl4_set_override_mode(DECK_MTL4_MODE_AUTO);
    deck_mtl4_queue_destroy(q);
    printf("  PASS (available=1, default=OFF, pool=%u, argBuf=%u, argTex=%u, argSmp=%u)\n",
           caps.allocator_pool_size, caps.max_arg_buffers, caps.max_arg_textures, caps.max_arg_samplers);
}

/* =========================================================================
 * TEST 2: Multi-pass Render -> Compute -> Intra-Encoder Barrier (no split)
 *         -> Compute -> Render -> Readback, byte-exact vs Metal 3
 * ========================================================================= */
static void test2_multipass_render_compute_render(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib) {
    printf("[Test 2] Multi-pass Render -> Compute (2 stages, 1 encoder) -> Render vs Metal 3...\n");
    const NSUInteger W = 128, H = 128;
    const MTLTextureUsage usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    id<MTLRenderPipelineState> rpsoSampled = make_rpso(dev, lib, @"vs_quad", @"fs_sampled", MTLPixelFormatRGBA8Unorm, NO, MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    id<MTLRenderPipelineState> rpsoBlend   = make_rpso(dev, lib, @"vs_quad", @"fs_sampled", MTLPixelFormatRGBA8Unorm, YES, MTLBlendOperationAdd, MTLBlendFactorSourceAlpha, MTLBlendFactorOneMinusSourceAlpha, MTLColorWriteMaskAll);
    id<MTLComputePipelineState> cpso1 = make_cpso(dev, lib, @"cs_pass1");
    id<MTLComputePipelineState> cpso2 = make_cpso(dev, lib, @"cs_pass2");
    id<MTLSamplerState> smpLin = make_sampler(dev, MTLSamplerMinMagFilterLinear);

    /* Input checkerboard texture */
    id<MTLTexture> srcTex = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModeShared, MTLTextureUsageShaderRead);
    uint8_t *px = (uint8_t *)malloc(W * H * 4);
    for (NSUInteger y = 0; y < H; y++) {
        for (NSUInteger x = 0; x < W; x++) {
            size_t idx = (y * W + x) * 4;
            px[idx + 0] = (uint8_t)((x * 2 + y) & 255);
            px[idx + 1] = (uint8_t)(((x ^ y) * 3) & 255);
            px[idx + 2] = (uint8_t)(((x / 8 + y / 8) & 1) ? 220 : 48);
            px[idx + 3] = 255;
        }
    }
    [srcTex replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:px bytesPerRow:W * 4];
    free(px);

    /* Vertex & Index buffers (baseVertex=2 tested on indexed draw!) */
    TestVert verts[8] = {
        /* 0..1 dummy padding */
        {0, 0, 0, 0}, {0, 0, 0, 0},
        /* 2..5 full-screen quad */
        {-1.0f, -1.0f, 0.0f, 0.0f},
        { 1.0f, -1.0f, 1.0f, 0.0f},
        { 1.0f,  1.0f, 1.0f, 1.0f},
        {-1.0f,  1.0f, 0.0f, 1.0f},
        /* 6..7 extra */
        {0, 0, 0, 0}, {0, 0, 0, 0},
    };
    uint16_t indices[6] = { 0, 1, 2, 0, 2, 3 }; /* with baseVertex=2 -> vertices 2,3,4,5 */
    TestDrawParams dprm[2] = {
        { {0.9f, 0.85f, 0.95f, 1.0f}, {0.0f, 0.0f, 1.0f, 1.0f} },
        { {0.7f, 0.8f, 0.6f, 0.65f},  {-0.15f, -0.10f, 0.75f, 0.75f} },
    };
    id<MTLBuffer> vbuf = [dev newBufferWithBytes:verts length:sizeof(verts) options:MTLResourceStorageModeShared];
    id<MTLBuffer> ibuf = [dev newBufferWithBytes:indices length:sizeof(indices) options:MTLResourceStorageModeShared];
    id<MTLBuffer> pbuf = [dev newBufferWithBytes:dprm length:sizeof(dprm) options:MTLResourceStorageModeShared];

    id<MTLTexture> rt1_3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtMid_3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtPost_3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtFin_3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLBuffer> rb3 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    id<MTLTexture> rt1_4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtMid_4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtPost_4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtFin_4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLBuffer> rb4 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    float modColor1[4] = {1.0f, 0.9f, 0.8f, 1.0f};
    float modColor2[4] = {0.95f, 1.0f, 0.9f, 1.0f};
    float csPrm1[4]    = {0.8f, 0.9f, 0.7f, 0.08f};
    float csPrm2[4]    = {0.6f, 0.4f, 0.03f, 0.04f};

    /* ---- Reference Metal 3 execution ---- */
    {
        id<MTLFence> f1 = [dev newFence], f2 = [dev newFence], f3 = [dev newFence], f4 = [dev newFence];
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        /* Pass 1: Render -> rt1_3 */
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = rt1_3;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1.0);
        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
        [re setRenderPipelineState:rpsoSampled];
        [re setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
        [re setVertexBuffer:vbuf offset:0 atIndex:0];
        [re setVertexBuffer:pbuf offset:0 atIndex:1];
        [re setFragmentTexture:srcTex atIndex:0];
        [re setFragmentSamplerState:smpLin atIndex:0];
        [re setFragmentBytes:modColor1 length:sizeof(modColor1) atIndex:0];
        [re drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16
                      indexBuffer:ibuf indexBufferOffset:0 instanceCount:1 baseVertex:2 baseInstance:0];
        [re updateFence:f1 afterStages:MTLRenderStageFragment];
        [re endEncoding];

        /* Pass 2a: Compute 1 -> rtMid_3 */
        id<MTLComputeCommandEncoder> ce1 = [cb computeCommandEncoder];
        [ce1 waitForFence:f1];
        [ce1 setComputePipelineState:cpso1];
        [ce1 setTexture:rt1_3 atIndex:0];
        [ce1 setTexture:rtMid_3 atIndex:1];
        [ce1 setBytes:csPrm1 length:sizeof(csPrm1) atIndex:0];
        [ce1 dispatchThreadgroups:MTLSizeMake(W / 8, H / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [ce1 updateFence:f2];
        [ce1 endEncoding];

        /* Pass 2b: Compute 2 -> rtPost_3 */
        id<MTLComputeCommandEncoder> ce2 = [cb computeCommandEncoder];
        [ce2 waitForFence:f2];
        [ce2 setComputePipelineState:cpso2];
        [ce2 setTexture:rtMid_3 atIndex:0];
        [ce2 setTexture:rtPost_3 atIndex:1];
        [ce2 setBytes:csPrm2 length:sizeof(csPrm2) atIndex:0];
        [ce2 dispatchThreadgroups:MTLSizeMake(W / 8, H / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [ce2 updateFence:f3];
        [ce2 endEncoding];

        /* Pass 3: Second Render -> rtFin_3 (instanced + baseVertex=2 + baseInstance=1) */
        MTLRenderPassDescriptor *rpd2 = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd2.colorAttachments[0].texture = rtFin_3;
        rpd2.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd2.colorAttachments[0].storeAction = MTLStoreActionStore;
        rpd2.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.05, 0.08, 1.0);
        id<MTLRenderCommandEncoder> re2 = [cb renderCommandEncoderWithDescriptor:rpd2];
        [re2 waitForFence:f3 beforeStages:MTLRenderStageFragment];
        [re2 setRenderPipelineState:rpsoBlend];
        [re2 setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
        [re2 setScissorRect:(MTLScissorRect){4, 4, W - 8, H - 8}];
        [re2 setVertexBuffer:vbuf offset:0 atIndex:0];
        [re2 setVertexBuffer:pbuf offset:sizeof(TestDrawParams) atIndex:1];
        [re2 setFragmentTexture:rtPost_3 atIndex:0];
        [re2 setFragmentSamplerState:smpLin atIndex:0];
        [re2 setFragmentBytes:modColor2 length:sizeof(modColor2) atIndex:0];
        [re2 drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16
                       indexBuffer:ibuf indexBufferOffset:0 instanceCount:3 baseVertex:2 baseInstance:1];
        [re2 updateFence:f4 afterStages:MTLRenderStageFragment];
        [re2 endEncoding];

        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be waitForFence:f4];
        [be copyFromTexture:rtFin_3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                 sourceSize:MTLSizeMake(W, H, 1) toBuffer:rb3 destinationOffset:0
     destinationBytesPerRow:W * 4 destinationBytesPerImage:W * H * 4];
        [be endEncoding];
        finish_mtl3(cb);
    }

    /* ---- DeckMetal4Backend execution (single batch, merged compute pass) ---- */
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 16, 0);
    assert(q4 != NULL);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 16384);

    /* Pass 1: Render -> rt1_4 */
    {
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt1_4);
        rp->colors[0].load_action = MTLLoadActionClear;
        rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_r = 0.1; rp->colors[0].clear_g = 0.2; rp->colors[0].clear_b = 0.3; rp->colors[0].clear_a = 1.0;

        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(rpsoSampled);

        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;

        DeckMTL4CmdSetBuffer *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb));
        vb->stage = DECK_MTL4_SHADER_VERTEX; vb->index = 0; vb->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
        DeckMTL4CmdSetBuffer *pb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*pb));
        pb->stage = DECK_MTL4_SHADER_VERTEX; pb->index = 1; pb->buffer_handle = DECK_MTL4_OBJ_HANDLE(pbuf);

        DeckMTL4CmdSetTexture *tx = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*tx));
        tx->stage = DECK_MTL4_SHADER_FRAGMENT; tx->index = 0; tx->texture_handle = DECK_MTL4_OBJ_HANDLE(srcTex);
        DeckMTL4CmdSetSampler *sm = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*sm));
        sm->stage = DECK_MTL4_SHADER_FRAGMENT; sm->index = 0; sm->sampler_handle = DECK_MTL4_OBJ_HANDLE(smpLin);

        DeckMTL4CmdSetBytes *sb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*sb) + sizeof(modColor1));
        sb->stage = DECK_MTL4_SHADER_FRAGMENT; sb->index = 0; sb->length = sizeof(modColor1);
        memcpy(sb + 1, modColor1, sizeof(modColor1));

        DeckMTL4CmdDrawIndexed *di = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW_INDEXED, sizeof(*di));
        di->primitive_type = MTLPrimitiveTypeTriangle;
        di->index_type = MTLIndexTypeUInt16;
        di->index_count = 6;
        di->index_buffer_handle = DECK_MTL4_OBJ_HANDLE(ibuf);
        di->instance_count = 1;
        di->base_vertex = 2;
        di->base_instance = 0;

        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    /* Pass 2: Merged 2-stage Compute in ONE MTL4ComputeCommandEncoder! */
    {
        DeckMTL4CmdBeginComputePass *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
        cp->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT;
        cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
        cp->wait_visibility = DECK_MTL4_VIS_DEVICE;

        /* Stage 2a */
        DeckMTL4CmdSetPSO *sp1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp1));
        sp1->pso = DECK_MTL4_OBJ_HANDLE(cpso1); sp1->tg_width = 8; sp1->tg_height = 8; sp1->tg_depth = 1;
        DeckMTL4CmdSetTexture *t0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t0));
        t0->index = 0; t0->texture_handle = DECK_MTL4_OBJ_HANDLE(rt1_4);
        DeckMTL4CmdSetTexture *t1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t1));
        t1->index = 1; t1->texture_handle = DECK_MTL4_OBJ_HANDLE(rtMid_4);
        DeckMTL4CmdSetBytes *cb1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*cb1) + sizeof(csPrm1));
        cb1->index = 0; cb1->length = sizeof(csPrm1); memcpy(cb1 + 1, csPrm1, sizeof(csPrm1));
        DeckMTL4CmdDispatch *d1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d1));
        d1->gx = (uint32_t)(W / 8); d1->gy = (uint32_t)(H / 8); d1->gz = 1;

        /* Intra-encoder barrier (NO encoder split!) */
        DeckMTL4CmdBarrier *bar = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*bar));
        bar->kind = DECK_MTL4_BARRIER_INTRA_ENCODER;
        bar->after_stages = DECK_MTL4_STAGE_DISPATCH;
        bar->before_stages = DECK_MTL4_STAGE_DISPATCH;
        bar->visibility = DECK_MTL4_VIS_DEVICE;

        /* Stage 2b in the SAME encoder */
        DeckMTL4CmdSetPSO *sp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp2));
        sp2->pso = DECK_MTL4_OBJ_HANDLE(cpso2); sp2->tg_width = 8; sp2->tg_height = 8; sp2->tg_depth = 1;
        DeckMTL4CmdSetTexture *t2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t2));
        t2->index = 0; t2->texture_handle = DECK_MTL4_OBJ_HANDLE(rtMid_4);
        DeckMTL4CmdSetTexture *t3 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t3));
        t3->index = 1; t3->texture_handle = DECK_MTL4_OBJ_HANDLE(rtPost_4);
        DeckMTL4CmdSetBytes *cb2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*cb2) + sizeof(csPrm2));
        cb2->index = 0; cb2->length = sizeof(csPrm2); memcpy(cb2 + 1, csPrm2, sizeof(csPrm2));
        DeckMTL4CmdDispatch *d2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d2));
        d2->gx = (uint32_t)(W / 8); d2->gy = (uint32_t)(H / 8); d2->gz = 1;

        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    /* Pass 3: Second Render -> rtFin_4 */
    {
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rtFin_4);
        rp->colors[0].load_action = MTLLoadActionClear;
        rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_r = 0.05; rp->colors[0].clear_g = 0.05; rp->colors[0].clear_b = 0.08; rp->colors[0].clear_a = 1.0;
        rp->wait_queue_stages = DECK_MTL4_STAGE_DISPATCH;
        rp->wait_before_stages = DECK_MTL4_STAGE_FRAGMENT;
        rp->wait_visibility = DECK_MTL4_VIS_DEVICE;

        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(rpsoBlend);

        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;
        DeckMTL4CmdScissor *sc = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SCISSOR, sizeof(*sc));
        sc->x = 4; sc->y = 4; sc->width = W - 8; sc->height = H - 8;

        DeckMTL4CmdSetBuffer *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb));
        vb->stage = DECK_MTL4_SHADER_VERTEX; vb->index = 0; vb->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
        DeckMTL4CmdSetBuffer *pb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*pb));
        pb->stage = DECK_MTL4_SHADER_VERTEX; pb->index = 1; pb->buffer_handle = DECK_MTL4_OBJ_HANDLE(pbuf);
        pb->offset = sizeof(TestDrawParams);

        DeckMTL4CmdSetTexture *tx = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*tx));
        tx->stage = DECK_MTL4_SHADER_FRAGMENT; tx->index = 0; tx->texture_handle = DECK_MTL4_OBJ_HANDLE(rtPost_4);
        DeckMTL4CmdSetSampler *sm = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*sm));
        sm->stage = DECK_MTL4_SHADER_FRAGMENT; sm->index = 0; sm->sampler_handle = DECK_MTL4_OBJ_HANDLE(smpLin);

        DeckMTL4CmdSetBytes *sb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*sb) + sizeof(modColor2));
        sb->stage = DECK_MTL4_SHADER_FRAGMENT; sb->index = 0; sb->length = sizeof(modColor2);
        memcpy(sb + 1, modColor2, sizeof(modColor2));

        DeckMTL4CmdDrawIndexed *di = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW_INDEXED, sizeof(*di));
        di->primitive_type = MTLPrimitiveTypeTriangle;
        di->index_type = MTLIndexTypeUInt16;
        di->index_count = 6;
        di->index_buffer_handle = DECK_MTL4_OBJ_HANDLE(ibuf);
        di->instance_count = 3;
        di->base_vertex = 2;
        di->base_instance = 1;

        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    /* Readback copy via unified MTL4ComputeCommandEncoder */
    {
        DeckMTL4CmdBeginComputePass *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
        cp->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT;
        cp->wait_before_stages = DECK_MTL4_STAGE_BLIT;
        cp->wait_visibility = DECK_MTL4_VIS_DEVICE;

        DeckMTL4CmdCopyT2B *t2b = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*t2b));
        t2b->src_texture = DECK_MTL4_OBJ_HANDLE(rtFin_4);
        t2b->size_w = W; t2b->size_h = H; t2b->size_d = 1;
        t2b->dst_buffer = DECK_MTL4_OBJ_HANDLE(rb4);
        t2b->bytes_per_row = (uint32_t)(W * 4);
        t2b->bytes_per_image = (uint32_t)(W * H * 4);
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE | DECK_MTL4_BATCH_FLAG_MEASURE_GPU;
    assert(deck_mtl4_execute_batch(q4, &req) == 1);

    DeckMTL4Stats st = {0};
    deck_mtl4_queue_get_stats(q4, &st);
    assert(st.render_encoders == 2);
    assert(st.compute_encoders == 2); /* 1 merged 2-dispatch compute encoder + 1 readback copy encoder */
    assert(st.compute_dispatches == 2);
    assert(st.intra_encoder_barriers == 1);
    assert(st.queue_barriers == 3);

    int diff = memcmp(rb3.contents, rb4.contents, W * H * 4);
    if (diff != 0) {
        const uint8_t *a = rb3.contents, *b = rb4.contents;
        for (size_t i = 0; i < W * H * 4; i++) {
            if (a[i] != b[i]) {
                fprintf(stderr, "Mismatch at byte %zu (px %zu ch %zu): mtl3=%u mtl4=%u\n",
                        i, i / 4, i % 4, a[i], b[i]);
                break;
            }
        }
        abort();
    }
    uint64_t cksum = checksum_bytes(rb4.contents, W * H * 4);
    assert(cksum != 0);

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    printf("  PASS (byte-exact %lux%lu, checksum=0x%016llx, compute_enc=%llu, intra_barriers=%llu, gpu=%.3fms)\n",
           (unsigned long)W, (unsigned long)H, (unsigned long long)cksum,
           (unsigned long long)st.compute_encoders, (unsigned long long)st.intra_encoder_barriers,
           (req.out_gpu_end_s - req.out_gpu_start_s) * 1000.0);
}

/* =========================================================================
 * TEST 3: Unified Buffer / Texture Copy & Mipmap (MTL4ComputeCommandEncoder)
 * ========================================================================= */
static void test3_unified_copy_and_mipmaps(id<MTLDevice> dev, id<MTLCommandQueue> q3) {
    printf("[Test 3] Unified Compute/Blit copy, fillBuffer & generateMipmaps vs Metal 3...\n");
    const NSUInteger W = 64, H = 64;
    const size_t BUF_SZ = W * H * 4;
    const size_t MIP1_SZ = (W / 2) * (H / 2) * 4;

    id<MTLBuffer> srcUpload = [dev newBufferWithLength:BUF_SZ options:MTLResourceStorageModeShared];
    uint8_t *sp = srcUpload.contents;
    for (NSUInteger y = 0; y < H; y++) {
        for (NSUInteger x = 0; x < W; x++) {
            size_t o = (y * W + x) * 4;
            sp[o + 0] = (uint8_t)((x * 4) & 255);
            sp[o + 1] = (uint8_t)((y * 4) & 255);
            sp[o + 2] = (uint8_t)(((x + y) * 2) & 255);
            sp[o + 3] = 255;
        }
    }

    /* Metal 3 resources */
    id<MTLBuffer> midBuf3 = [dev newBufferWithLength:BUF_SZ options:MTLResourceStorageModePrivate];
    id<MTLBuffer> outBuf3 = [dev newBufferWithLength:BUF_SZ options:MTLResourceStorageModeShared];
    id<MTLBuffer> rbMip0_3 = [dev newBufferWithLength:BUF_SZ options:MTLResourceStorageModeShared];
    id<MTLBuffer> rbMip1_3 = [dev newBufferWithLength:MIP1_SZ options:MTLResourceStorageModeShared];
    id<MTLTexture> texA3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 4, MTLStorageModePrivate, MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget);
    id<MTLTexture> texB3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 4, MTLStorageModePrivate, MTLTextureUsageShaderRead);

    /* Metal 4 resources */
    id<MTLBuffer> midBuf4 = [dev newBufferWithLength:BUF_SZ options:MTLResourceStorageModePrivate];
    id<MTLBuffer> outBuf4 = [dev newBufferWithLength:BUF_SZ options:MTLResourceStorageModeShared];
    id<MTLBuffer> rbMip0_4 = [dev newBufferWithLength:BUF_SZ options:MTLResourceStorageModeShared];
    id<MTLBuffer> rbMip1_4 = [dev newBufferWithLength:MIP1_SZ options:MTLResourceStorageModeShared];
    id<MTLTexture> texA4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 4, MTLStorageModePrivate, MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget);
    id<MTLTexture> texB4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 4, MTLStorageModePrivate, MTLTextureUsageShaderRead);

    /* Metal 3 reference */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be fillBuffer:midBuf3 range:NSMakeRange(0, BUF_SZ) value:0x5A];
        [be copyFromBuffer:srcUpload sourceOffset:256 toBuffer:midBuf3 destinationOffset:512 size:BUF_SZ - 1024];
        [be copyFromBuffer:midBuf3 sourceOffset:0 toBuffer:outBuf3 destinationOffset:0 size:BUF_SZ];
        [be copyFromBuffer:srcUpload sourceOffset:0 sourceBytesPerRow:W * 4 sourceBytesPerImage:BUF_SZ
                sourceSize:MTLSizeMake(W, H, 1) toTexture:texA3 destinationSlice:0 destinationLevel:0
         destinationOrigin:MTLOriginMake(0, 0, 0)];
        [be generateMipmapsForTexture:texA3];
        [be copyFromTexture:texA3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                 sourceSize:MTLSizeMake(W, H, 1) toTexture:texB3 destinationSlice:0 destinationLevel:0
          destinationOrigin:MTLOriginMake(0, 0, 0)];
        [be copyFromTexture:texA3 sourceSlice:0 sourceLevel:1 sourceOrigin:MTLOriginMake(0, 0, 0)
                 sourceSize:MTLSizeMake(W / 2, H / 2, 1) toTexture:texB3 destinationSlice:0 destinationLevel:1
          destinationOrigin:MTLOriginMake(0, 0, 0)];
        [be copyFromTexture:texB3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                 sourceSize:MTLSizeMake(W, H, 1) toBuffer:rbMip0_3 destinationOffset:0
     destinationBytesPerRow:W * 4 destinationBytesPerImage:BUF_SZ];
        [be copyFromTexture:texB3 sourceSlice:0 sourceLevel:1 sourceOrigin:MTLOriginMake(0, 0, 0)
                 sourceSize:MTLSizeMake(W / 2, H / 2, 1) toBuffer:rbMip1_3 destinationOffset:0
     destinationBytesPerRow:(W / 2) * 4 destinationBytesPerImage:MIP1_SZ];
        [be endEncoding];
        finish_mtl3(cb);
    }

    /* Metal 4 unified single MTL4ComputeCommandEncoder */
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 16, 0);
    assert(q4 != NULL);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 8192);

    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(DeckMTL4CmdBeginComputePass));
    DeckMTL4CmdFillBuffer *fb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_FILL_BUFFER, sizeof(*fb));
    fb->buffer = DECK_MTL4_OBJ_HANDLE(midBuf4); fb->offset = 0; fb->length = BUF_SZ; fb->value = 0x5A;

    DeckMTL4CmdBarrier *b1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*b1));
    b1->kind = DECK_MTL4_BARRIER_INTRA_ENCODER; b1->after_stages = DECK_MTL4_STAGE_BLIT; b1->before_stages = DECK_MTL4_STAGE_BLIT; b1->visibility = DECK_MTL4_VIS_DEVICE;

    DeckMTL4CmdCopyB2B *c1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_BUFFER_TO_BUFFER, sizeof(*c1));
    c1->src_buffer = DECK_MTL4_OBJ_HANDLE(srcUpload); c1->src_offset = 256;
    c1->dst_buffer = DECK_MTL4_OBJ_HANDLE(midBuf4); c1->dst_offset = 512; c1->size = BUF_SZ - 1024;

    DeckMTL4CmdBarrier *b2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*b2));
    b2->kind = DECK_MTL4_BARRIER_INTRA_ENCODER; b2->after_stages = DECK_MTL4_STAGE_BLIT; b2->before_stages = DECK_MTL4_STAGE_BLIT; b2->visibility = DECK_MTL4_VIS_DEVICE;

    DeckMTL4CmdCopyB2B *c2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_BUFFER_TO_BUFFER, sizeof(*c2));
    c2->src_buffer = DECK_MTL4_OBJ_HANDLE(midBuf4); c2->dst_buffer = DECK_MTL4_OBJ_HANDLE(outBuf4); c2->size = BUF_SZ;

    DeckMTL4CmdCopyB2T *b2t = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_BUFFER_TO_TEXTURE, sizeof(*b2t));
    b2t->src_buffer = DECK_MTL4_OBJ_HANDLE(srcUpload); b2t->bytes_per_row = (uint32_t)(W * 4); b2t->bytes_per_image = (uint32_t)BUF_SZ;
    b2t->size_w = W; b2t->size_h = H; b2t->size_d = 1; b2t->dst_texture = DECK_MTL4_OBJ_HANDLE(texA4);

    DeckMTL4CmdBarrier *b3 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*b3));
    b3->kind = DECK_MTL4_BARRIER_INTRA_ENCODER; b3->after_stages = DECK_MTL4_STAGE_BLIT; b3->before_stages = DECK_MTL4_STAGE_BLIT; b3->visibility = DECK_MTL4_VIS_DEVICE;

    DeckMTL4CmdGenMipmaps *gm = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_GENERATE_MIPMAPS, sizeof(*gm));
    gm->texture = DECK_MTL4_OBJ_HANDLE(texA4);

    DeckMTL4CmdBarrier *b4 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*b4));
    b4->kind = DECK_MTL4_BARRIER_INTRA_ENCODER; b4->after_stages = DECK_MTL4_STAGE_BLIT; b4->before_stages = DECK_MTL4_STAGE_BLIT; b4->visibility = DECK_MTL4_VIS_DEVICE;

    DeckMTL4CmdCopyT2T *tt0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_TEXTURE, sizeof(*tt0));
    tt0->src_texture = DECK_MTL4_OBJ_HANDLE(texA4); tt0->dst_texture = DECK_MTL4_OBJ_HANDLE(texB4);
    tt0->size_w = W; tt0->size_h = H; tt0->size_d = 1;

    DeckMTL4CmdCopyT2T *tt1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_TEXTURE, sizeof(*tt1));
    tt1->src_texture = DECK_MTL4_OBJ_HANDLE(texA4); tt1->src_level = 1;
    tt1->dst_texture = DECK_MTL4_OBJ_HANDLE(texB4); tt1->dst_level = 1;
    tt1->size_w = W / 2; tt1->size_h = H / 2; tt1->size_d = 1;

    DeckMTL4CmdBarrier *b5 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*b5));
    b5->kind = DECK_MTL4_BARRIER_INTRA_ENCODER; b5->after_stages = DECK_MTL4_STAGE_BLIT; b5->before_stages = DECK_MTL4_STAGE_BLIT; b5->visibility = DECK_MTL4_VIS_DEVICE;

    DeckMTL4CmdCopyT2B *tb0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*tb0));
    tb0->src_texture = DECK_MTL4_OBJ_HANDLE(texB4); tb0->dst_buffer = DECK_MTL4_OBJ_HANDLE(rbMip0_4);
    tb0->size_w = W; tb0->size_h = H; tb0->size_d = 1; tb0->bytes_per_row = (uint32_t)(W * 4); tb0->bytes_per_image = (uint32_t)BUF_SZ;

    DeckMTL4CmdCopyT2B *tb1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*tb1));
    tb1->src_texture = DECK_MTL4_OBJ_HANDLE(texB4); tb1->src_level = 1; tb1->dst_buffer = DECK_MTL4_OBJ_HANDLE(rbMip1_4);
    tb1->size_w = W / 2; tb1->size_h = H / 2; tb1->size_d = 1; tb1->bytes_per_row = (uint32_t)((W / 2) * 4); tb1->bytes_per_image = (uint32_t)MIP1_SZ;

    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &req) == 1);

    DeckMTL4Stats st = {0};
    deck_mtl4_queue_get_stats(q4, &st);
    assert(st.compute_encoders == 1);
    assert(st.copy_ops == 9);
    assert(memcmp(outBuf3.contents, outBuf4.contents, BUF_SZ) == 0);
    assert(memcmp(rbMip0_3.contents, rbMip0_4.contents, BUF_SZ) == 0);
    assert(memcmp(rbMip1_3.contents, rbMip1_4.contents, MIP1_SZ) == 0);
    assert(((const uint8_t *)outBuf4.contents)[0] == 0x5A);
    assert(((const uint8_t *)outBuf4.contents)[512] == sp[256]);

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    printf("  PASS (1 unified compute encoder, 9 copy/fill/mip ops, 0 byte diff across buf+mip0+mip1)\n");
}

/* =========================================================================
 * TEST 4: 64-Frame MTL4CommandAllocator Ring Reuse + Cross-Queue SharedEvent
 * ========================================================================= */
static void test4_allocator_ring_64_frames(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib) {
    printf("[Test 4] 64-frame MTL4CommandAllocator ring reuse & cross-queue MTLSharedEvent...\n");
    const NSUInteger W = 32, H = 32;
    id<MTLRenderPipelineState> rpso = make_rpso(dev, lib, @"vs_bench", @"fs_bench", MTLPixelFormatRGBA8Unorm, NO, MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    id<MTLComputePipelineState> cpso = make_cpso(dev, lib, @"cs_frame_stamp");

    float tri[12] = {-1, -1, 0, 0,  3, -1, 0, 0,  -1, 3, 0, 0};
    id<MTLBuffer> vbuf = [dev newBufferWithBytes:tri length:sizeof(tri) options:MTLResourceStorageModeShared];
    id<MTLTexture> rt = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLBuffer> outBuf = [dev newBufferWithLength:64 * 16 * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    id<MTLBuffer> crossBuf = [dev newBufferWithLength:64 * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    memset(outBuf.contents, 0, outBuf.length);
    memset(crossBuf.contents, 0, crossBuf.length);

    id<MTLSharedEvent> sharedEv = [dev newSharedEvent];
    uint64_t evVal = 0;

    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 16, 0);
    assert(q4 != NULL);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 8192);

    for (uint32_t frame = 0; frame < 64; frame++) {
        deck_mtl4_bb_reset(&bb);
        float rVal = (float)((frame * 3u + 17u) & 255u) / 255.0f;
        float gVal = (float)((frame * 5u + 41u) & 255u) / 255.0f;
        float xform[4] = {0.0f, 0.0f, 1.0f, 1.0f};
        float col[4] = {rVal, gVal, 0.25f, 1.0f};
        uint32_t info[4] = {frame, 0, 0, 0};

        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt);
        rp->colors[0].load_action = MTLLoadActionClear;
        rp->colors[0].store_action = MTLStoreActionStore;
        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(rpso);
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;
        DeckMTL4CmdSetBuffer *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb));
        vb->stage = DECK_MTL4_SHADER_VERTEX; vb->index = 0; vb->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
        DeckMTL4CmdSetBytes *xf = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*xf) + sizeof(xform));
        xf->stage = DECK_MTL4_SHADER_VERTEX; xf->index = 1; xf->length = sizeof(xform); memcpy(xf + 1, xform, sizeof(xform));
        DeckMTL4CmdSetBytes *fc = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*fc) + sizeof(col));
        fc->stage = DECK_MTL4_SHADER_FRAGMENT; fc->index = 0; fc->length = sizeof(col); memcpy(fc + 1, col, sizeof(col));
        DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
        dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4CmdBeginComputePass *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
        cp->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT;
        cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
        cp->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdSetPSO *csp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*csp));
        csp->pso = DECK_MTL4_OBJ_HANDLE(cpso); csp->tg_width = 16; csp->tg_height = 1; csp->tg_depth = 1;
        DeckMTL4CmdSetTexture *ct = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*ct));
        ct->index = 0; ct->texture_handle = DECK_MTL4_OBJ_HANDLE(rt);
        DeckMTL4CmdSetBuffer *cbuf = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*cbuf));
        cbuf->index = 0; cbuf->buffer_handle = DECK_MTL4_OBJ_HANDLE(outBuf); cbuf->offset = frame * 16 * sizeof(uint32_t);
        DeckMTL4CmdSetBytes *cinfo = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*cinfo) + sizeof(info));
        cinfo->index = 1; cinfo->length = sizeof(info); memcpy(cinfo + 1, info, sizeof(info));
        DeckMTL4CmdDispatch *disp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*disp));
        disp->gx = 1; disp->gy = 1; disp->gz = 1;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4BatchReq req = {0};
        req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
        req.cmds_bytes = (uint64_t)bb.used;
        req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_ROUND_ROBIN;
        if (evVal > 0) {
            req.wait_event_handle = DECK_MTL4_OBJ_HANDLE(sharedEv);
            req.wait_value = evVal;
        }
        uint64_t sig4 = ++evVal;
        req.signal_event_handle = DECK_MTL4_OBJ_HANDLE(sharedEv);
        req.signal_value = sig4;
        assert(deck_mtl4_execute_batch(q4, &req) == 1);

        /* Every 8th frame, test Metal 4 -> Metal 3 -> Metal 4 cross-queue SharedEvent handoff */
        if ((frame & 7u) == 7u) {
            id<MTLCommandBuffer> cb3 = [q3 commandBuffer];
            [cb3 encodeWaitForEvent:sharedEv value:sig4];
            id<MTLBlitCommandEncoder> be = [cb3 blitCommandEncoder];
            [be copyFromBuffer:outBuf sourceOffset:frame * 16 * sizeof(uint32_t)
                      toBuffer:crossBuf destinationOffset:frame * sizeof(uint32_t) size:sizeof(uint32_t)];
            [be endEncoding];
            uint64_t sig3 = ++evVal;
            [cb3 encodeSignalEvent:sharedEv value:sig3];
            [cb3 commit];
        }
    }

    assert(deck_mtl4_queue_wait_idle(q4, 10000) == 1);
    assert([sharedEv waitUntilSignaledValue:evVal timeoutMS:10000]);

    const uint32_t *words = (const uint32_t *)outBuf.contents;
    const uint32_t *cross = (const uint32_t *)crossBuf.contents;
    for (uint32_t frame = 0; frame < 64; frame++) {
        uint32_t r = (frame * 3u + 17u) & 255u;
        uint32_t g = (frame * 5u + 41u) & 255u;
        for (uint32_t gid = 0; gid < 16; gid++) {
            uint32_t expected = frame * 1000u + r * 3u + g + gid;
            uint32_t actual = words[frame * 16 + gid];
            assert(actual == expected);
        }
        if ((frame & 7u) == 7u) {
            uint32_t expected0 = frame * 1000u + r * 3u + g;
            assert(cross[frame] == expected0);
        }
    }

    DeckMTL4Stats st = {0};
    deck_mtl4_queue_get_stats(q4, &st);
    assert(st.batches_submitted == 64);
    assert(st.allocator_resets == 48); /* 16 initial slots + 48 recycled resets = 64 frames */

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    printf("  PASS (64 frames verified, allocator_resets=%llu, allocator_waits=%llu, 8 cross-queue MTL4<->MTL3 handoffs exact)\n",
           (unsigned long long)st.allocator_resets, (unsigned long long)st.allocator_waits);
}

/* =========================================================================
 * TEST 5: MTL4ArgumentTable per-draw snapshot (buffer/offset/setBytes/tex/sampler)
 * ========================================================================= */
static void test5_argument_table_snapshots(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib) {
    printf("[Test 5] MTL4ArgumentTable buffer/offset/setBytes/texture/sampler snapshots...\n");
    const NSUInteger W = 96, H = 32;
    id<MTLRenderPipelineState> rpso = make_rpso(dev, lib, @"vs_quad", @"fs_sampled", MTLPixelFormatRGBA8Unorm, NO, MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    id<MTLSamplerState> smpNear = make_sampler(dev, MTLSamplerMinMagFilterNearest);
    id<MTLSamplerState> smpLin  = make_sampler(dev, MTLSamplerMinMagFilterLinear);

    /* Two 2x2 textures with distinct colors so nearest vs linear differs visibly */
    id<MTLTexture> texA = make_tex2d(dev, 2, 2, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModeShared, MTLTextureUsageShaderRead);
    id<MTLTexture> texB = make_tex2d(dev, 2, 2, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModeShared, MTLTextureUsageShaderRead);
    uint8_t dataA[16] = { 255,0,0,255,  0,255,0,255,  0,0,255,255,  255,255,0,255 };
    uint8_t dataB[16] = { 0,255,255,255, 255,0,255,255, 128,128,128,255, 255,128,0,255 };
    [texA replaceRegion:MTLRegionMake2D(0, 0, 2, 2) mipmapLevel:0 withBytes:dataA bytesPerRow:8];
    [texB replaceRegion:MTLRegionMake2D(0, 0, 2, 2) mipmapLevel:0 withBytes:dataB bytesPerRow:8];

    TestVert quad[6] = {
        {-1,-1, 0,0}, {1,-1, 1,0}, {1,1, 1,1},
        {-1,-1, 0,0}, {1,1, 1,1},  {-1,1, 0,1},
    };
    id<MTLBuffer> vbuf = [dev newBufferWithBytes:quad length:sizeof(quad) options:MTLResourceStorageModeShared];

    /* Packed buffer with 3 draw parameter blocks at offsets 0, 256, 512 */
    id<MTLBuffer> ubuf = [dev newBufferWithLength:1024 options:MTLResourceStorageModeShared];
    TestDrawParams *dp0 = (TestDrawParams *)((uint8_t *)ubuf.contents + 0);
    TestDrawParams *dp1 = (TestDrawParams *)((uint8_t *)ubuf.contents + 256);
    TestDrawParams *dp2 = (TestDrawParams *)((uint8_t *)ubuf.contents + 512);
    *dp0 = (TestDrawParams){ {1.0f, 1.0f, 1.0f, 1.0f}, {-0.666f, 0.0f, 0.333f, 1.0f} };
    *dp1 = (TestDrawParams){ {0.9f, 0.8f, 1.0f, 1.0f}, { 0.0f,   0.0f, 0.333f, 1.0f} };
    *dp2 = (TestDrawParams){ {0.8f, 1.0f, 0.9f, 1.0f}, { 0.666f, 0.0f, 0.333f, 1.0f} };

    float mod0[4] = {1.0f, 1.0f, 1.0f, 1.0f};
    float mod1[4] = {0.8f, 0.9f, 1.0f, 1.0f};
    float mod2[4] = {1.0f, 0.7f, 0.8f, 1.0f};

    id<MTLTexture> rt3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLTexture> rt4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLBuffer> rb3 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> rb4 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    /* Metal 3 reference */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = rt3;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
        [re setRenderPipelineState:rpso];
        [re setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
        [re setVertexBuffer:vbuf offset:0 atIndex:0];
        /* Draw 0: offset 0, texA, nearest */
        [re setVertexBuffer:ubuf offset:0 atIndex:1];
        [re setFragmentTexture:texA atIndex:0];
        [re setFragmentSamplerState:smpNear atIndex:0];
        [re setFragmentBytes:mod0 length:sizeof(mod0) atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        /* Draw 1: setVertexBufferOffset 256, texB, linear */
        [re setVertexBufferOffset:256 atIndex:1];
        [re setFragmentTexture:texB atIndex:0];
        [re setFragmentSamplerState:smpLin atIndex:0];
        [re setFragmentBytes:mod1 length:sizeof(mod1) atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        /* Draw 2: setVertexBufferOffset 512, texA, linear */
        [re setVertexBufferOffset:512 atIndex:1];
        [re setFragmentTexture:texA atIndex:0];
        [re setFragmentSamplerState:smpLin atIndex:0];
        [re setFragmentBytes:mod2 length:sizeof(mod2) atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [re endEncoding];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:rt3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                 sourceSize:MTLSizeMake(W,H,1) toBuffer:rb3 destinationOffset:0
     destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be endEncoding];
        finish_mtl3(cb);
    }

    /* Metal 4 ArgumentTable */
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 16, 0);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 8192);
    DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
    rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt4);
    rp->colors[0].load_action = MTLLoadActionClear; rp->colors[0].store_action = MTLStoreActionStore;
    DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
    sp->pso = DECK_MTL4_OBJ_HANDLE(rpso);
    DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
    vp->width = W; vp->height = H; vp->zfar = 1.0;

    DeckMTL4CmdSetBuffer *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb));
    vb->stage = DECK_MTL4_SHADER_VERTEX; vb->index = 0; vb->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
    DeckMTL4CmdSetBuffer *ub = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*ub));
    ub->stage = DECK_MTL4_SHADER_VERTEX; ub->index = 1; ub->buffer_handle = DECK_MTL4_OBJ_HANDLE(ubuf); ub->offset = 0;

    /* Draw 0 */
    DeckMTL4CmdSetTexture *t0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*t0));
    t0->stage = DECK_MTL4_SHADER_FRAGMENT; t0->index = 0; t0->texture_handle = DECK_MTL4_OBJ_HANDLE(texA);
    DeckMTL4CmdSetSampler *s0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*s0));
    s0->stage = DECK_MTL4_SHADER_FRAGMENT; s0->index = 0; s0->sampler_handle = DECK_MTL4_OBJ_HANDLE(smpNear);
    DeckMTL4CmdSetBytes *m0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*m0) + sizeof(mod0));
    m0->stage = DECK_MTL4_SHADER_FRAGMENT; m0->index = 0; m0->length = sizeof(mod0); memcpy(m0 + 1, mod0, sizeof(mod0));
    DeckMTL4CmdDraw *d0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*d0));
    d0->primitive_type = MTLPrimitiveTypeTriangle; d0->vertex_count = 6; d0->instance_count = 1;

    /* Draw 1 via setBufferOffset */
    DeckMTL4CmdSetBufferOffset *bo1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER_OFFSET, sizeof(*bo1));
    bo1->stage = DECK_MTL4_SHADER_VERTEX; bo1->index = 1; bo1->offset = 256;
    DeckMTL4CmdSetTexture *t1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*t1));
    t1->stage = DECK_MTL4_SHADER_FRAGMENT; t1->index = 0; t1->texture_handle = DECK_MTL4_OBJ_HANDLE(texB);
    DeckMTL4CmdSetSampler *s1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*s1));
    s1->stage = DECK_MTL4_SHADER_FRAGMENT; s1->index = 0; s1->sampler_handle = DECK_MTL4_OBJ_HANDLE(smpLin);
    DeckMTL4CmdSetBytes *m1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*m1) + sizeof(mod1));
    m1->stage = DECK_MTL4_SHADER_FRAGMENT; m1->index = 0; m1->length = sizeof(mod1); memcpy(m1 + 1, mod1, sizeof(mod1));
    DeckMTL4CmdDraw *d1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*d1));
    d1->primitive_type = MTLPrimitiveTypeTriangle; d1->vertex_count = 6; d1->instance_count = 1;

    /* Draw 2 via setBufferOffset */
    DeckMTL4CmdSetBufferOffset *bo2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER_OFFSET, sizeof(*bo2));
    bo2->stage = DECK_MTL4_SHADER_VERTEX; bo2->index = 1; bo2->offset = 512;
    DeckMTL4CmdSetTexture *t2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*t2));
    t2->stage = DECK_MTL4_SHADER_FRAGMENT; t2->index = 0; t2->texture_handle = DECK_MTL4_OBJ_HANDLE(texA);
    DeckMTL4CmdSetSampler *s2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*s2));
    s2->stage = DECK_MTL4_SHADER_FRAGMENT; s2->index = 0; s2->sampler_handle = DECK_MTL4_OBJ_HANDLE(smpLin);
    DeckMTL4CmdSetBytes *m2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*m2) + sizeof(mod2));
    m2->stage = DECK_MTL4_SHADER_FRAGMENT; m2->index = 0; m2->length = sizeof(mod2); memcpy(m2 + 1, mod2, sizeof(mod2));
    DeckMTL4CmdDraw *d2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*d2));
    d2->primitive_type = MTLPrimitiveTypeTriangle; d2->vertex_count = 6; d2->instance_count = 1;

    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

    DeckMTL4CmdBeginComputePass *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
    cp->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT; cp->wait_before_stages = DECK_MTL4_STAGE_BLIT; cp->wait_visibility = DECK_MTL4_VIS_DEVICE;
    DeckMTL4CmdCopyT2B *t2b = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*t2b));
    t2b->src_texture = DECK_MTL4_OBJ_HANDLE(rt4); t2b->dst_buffer = DECK_MTL4_OBJ_HANDLE(rb4);
    t2b->size_w = W; t2b->size_h = H; t2b->size_d = 1; t2b->bytes_per_row = (uint32_t)(W * 4); t2b->bytes_per_image = (uint32_t)(W * H * 4);
    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &req) == 1);
    assert(memcmp(rb3.contents, rb4.contents, W * H * 4) == 0);

    /* Ensure the 3 tiles actually produced distinct pixel patterns */
    const uint8_t *p = rb4.contents;
    uint32_t pLeft, pMid, pRight;
    memcpy(&pLeft,  p + (16 * W + 16) * 4, 4);
    memcpy(&pMid,   p + (16 * W + 48) * 4, 4);
    memcpy(&pRight, p + (16 * W + 80) * 4, 4);
    assert(pLeft != pMid && pMid != pRight && pLeft != pRight);

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    printf("  PASS (3 tiles distinct: 0x%08x / 0x%08x / 0x%08x, byte-exact vs Metal 3)\n", pLeft, pMid, pRight);
}

/* =========================================================================
 * TEST 6: Graceful Fallback to Metal 3 (zero queue pollution)
 * ========================================================================= */
static void test6_graceful_fallback(id<MTLDevice> dev, id<MTLCommandQueue> q3) {
    printf("[Test 6] Graceful fallback detection & Metal 3 recovery...\n");
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 16, 0);
    assert(q4 != NULL);

    id<MTLBuffer> buf = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLTexture> rt = make_tex2d(dev, 16, 16, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 4096);

    /* 6a: Force fallback flag */
    DeckMTL4CmdFillBuffer *f0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_FILL_BUFFER, sizeof(*f0));
    f0->buffer = DECK_MTL4_OBJ_HANDLE(buf); f0->length = 256; f0->value = 0xAA;
    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_FORCE_FALLBACK | DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY;
    assert(deck_mtl4_execute_batch(q4, &req) == 0);
    assert(req.out_fallback_reason == DECK_MTL4_FB_FORCED);

    /* 6b: Unsupported op marker (simulating GS/Tess/MetalFX) */
    deck_mtl4_bb_reset(&bb);
    DeckMTL4CmdFallbackMarker *fm = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_FALLBACK_MARKER, sizeof(*fm));
    fm->reason = DECK_MTL4_FB_UNSUPPORTED_OP; fm->original_op = 0xBEEF;
    memset(&req, 0, sizeof(req));
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    assert(deck_mtl4_execute_batch(q4, &req) == 0);
    assert(req.out_fallback_reason == DECK_MTL4_FB_UNSUPPORTED_OP);
    assert(req.out_unsupported_op == 0xBEEF);

    /* 6c: Out-of-range buffer bind index (31 >= 31) */
    deck_mtl4_bb_reset(&bb);
    DeckMTL4CmdSetBuffer *sb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*sb));
    sb->index = 31; sb->buffer_handle = DECK_MTL4_OBJ_HANDLE(buf);
    memset(&req, 0, sizeof(req));
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    assert(deck_mtl4_execute_batch(q4, &req) == 0);
    assert(req.out_fallback_reason == DECK_MTL4_FB_BIND_OUT_OF_RANGE);

    /* 6d: MTLStoreActionUnknown (rp_late deferred store action) */
    deck_mtl4_bb_reset(&bb);
    DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
    rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt);
    rp->colors[0].load_action = MTLLoadActionClear;
    rp->colors[0].store_action = MTLStoreActionUnknown;
    memset(&req, 0, sizeof(req));
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    assert(deck_mtl4_execute_batch(q4, &req) == 0);
    assert(req.out_fallback_reason == DECK_MTL4_FB_STORE_UNKNOWN);

    /* 6e: Fallback executes on Metal 3, then same DeckMTL4Queue resumes normally */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be fillBuffer:buf range:NSMakeRange(0, 128) value:0x33];
        [be endEncoding];
        finish_mtl3(cb);
        assert(((const uint8_t *)buf.contents)[0] == 0x33);
    }
    deck_mtl4_bb_reset(&bb);
    DeckMTL4CmdFillBuffer *f1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_FILL_BUFFER, sizeof(*f1));
    f1->buffer = DECK_MTL4_OBJ_HANDLE(buf); f1->offset = 128; f1->length = 128; f1->value = 0x77;
    memset(&req, 0, sizeof(req));
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &req) == 1);
    assert(((const uint8_t *)buf.contents)[0] == 0x33);
    assert(((const uint8_t *)buf.contents)[128] == 0x77);

    DeckMTL4Stats st = {0};
    deck_mtl4_queue_get_stats(q4, &st);
    assert(st.batches_fallback == 4);
    assert(st.batches_submitted == 1);

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    printf("  PASS (4 fallback reasons cleanly rejected, Metal 3 recovery & MTL4 resume verified)\n");
}

/* =========================================================================
 * BENCHMARK 1: 16,000 Draws with 16 genuinely distinct blend/writeMask PSOs
 *              (d & 15, fixing prior d & 3 mask bias!)
 * ========================================================================= */
static void bench1_16k_draws_16_psos(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib, int validationMode) {
    printf("\n[Bench 1] 16,000 Draws x 16 distinct blend/writeMask PSOs (d & 15)%s...\n",
           validationMode ? " [MTL_DEBUG_LAYER validation mode]" : "");
    const int NDRAWS = 16000;
    const NSUInteger W = 256, H = 256;
    const int WARMUP = validationMode ? 1 : 4;
    const int ITERS  = validationMode ? 3 : 21;

    /* 16 genuinely distinct (blendingEnabled, blendOp, srcFactor, dstFactor, writeMask) PSOs */
    static const struct {
        BOOL blend;
        MTLBlendOperation op;
        MTLBlendFactor srcF;
        MTLBlendFactor dstF;
        MTLColorWriteMask mask;
    } kPsoCfg[16] = {
        { NO,  MTLBlendOperationAdd,             MTLBlendFactorOne,                 MTLBlendFactorZero,                     MTLColorWriteMaskAll },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorSourceAlpha,         MTLBlendFactorOneMinusSourceAlpha,      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorOne,                 MTLBlendFactorOne,                      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationSubtract,        MTLBlendFactorSourceAlpha,         MTLBlendFactorOne,                      MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue },
        { YES, MTLBlendOperationReverseSubtract, MTLBlendFactorOneMinusSourceAlpha, MTLBlendFactorOne,                      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationMin,             MTLBlendFactorOne,                 MTLBlendFactorOne,                      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationMax,             MTLBlendFactorOne,                 MTLBlendFactorOne,                      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorDestinationColor,    MTLBlendFactorSourceColor,              MTLColorWriteMaskRed | MTLColorWriteMaskGreen },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorSourceAlpha,         MTLBlendFactorOne,                      MTLColorWriteMaskGreen | MTLColorWriteMaskBlue },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorOneMinusDestinationColor, MTLBlendFactorSourceAlpha,         MTLColorWriteMaskRed | MTLColorWriteMaskBlue },
        { NO,  MTLBlendOperationAdd,             MTLBlendFactorOne,                 MTLBlendFactorZero,                     MTLColorWriteMaskRed | MTLColorWriteMaskAlpha },
        { NO,  MTLBlendOperationAdd,             MTLBlendFactorOne,                 MTLBlendFactorZero,                     MTLColorWriteMaskGreen | MTLColorWriteMaskAlpha },
        { NO,  MTLBlendOperationAdd,             MTLBlendFactorOne,                 MTLBlendFactorZero,                     MTLColorWriteMaskBlue | MTLColorWriteMaskAlpha },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorDestinationAlpha,    MTLBlendFactorOneMinusSourceAlpha,      MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorOne,                 MTLBlendFactorOneMinusSourceColor,      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorSourceColor,         MTLBlendFactorOneMinusDestinationAlpha, MTLColorWriteMaskAll },
    };

    id<MTLRenderPipelineState> psos[16];
    for (int i = 0; i < 16; i++) {
        psos[i] = make_rpso(dev, lib, @"vs_bench", @"fs_bench", MTLPixelFormatRGBA8Unorm,
                            kPsoCfg[i].blend, kPsoCfg[i].op, kPsoCfg[i].srcF, kPsoCfg[i].dstF, kPsoCfg[i].mask);
    }

    float tri[12] = { -0.05f, -0.05f, 0, 0,  0.05f, -0.05f, 0, 0,  0.0f, 0.05f, 0, 0 };
    id<MTLBuffer> vbuf = [dev newBufferWithBytes:tri length:sizeof(tri) options:MTLResourceStorageModeShared];

    /* 256 distinct xform & color slots (aligned 16 bytes) */
    id<MTLBuffer> xbuf = [dev newBufferWithLength:256 * 16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> cbuf = [dev newBufferWithLength:256 * 16 options:MTLResourceStorageModeShared];
    float *xp = xbuf.contents, *cp = cbuf.contents;
    for (int i = 0; i < 256; i++) {
        float gx = ((float)(i & 15) / 15.0f) * 1.6f - 0.8f;
        float gy = ((float)(i >> 4) / 15.0f) * 1.6f - 0.8f;
        xp[i * 4 + 0] = gx; xp[i * 4 + 1] = gy; xp[i * 4 + 2] = 0.8f; xp[i * 4 + 3] = 0.8f;
        cp[i * 4 + 0] = (float)((i * 7 + 13) & 255) / 255.0f;
        cp[i * 4 + 1] = (float)((i * 11 + 29) & 255) / 255.0f;
        cp[i * 4 + 2] = (float)((i * 17 + 53) & 255) / 255.0f;
        cp[i * 4 + 3] = 0.35f;
    }

    id<MTLTexture> rt3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLTexture> rt4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLBuffer> rb3 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> rb4 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    id<MTLFence> fence3 = [dev newFence];

    /* Residency set for Metal 4 (realistic steady state: resources resident on queue) */
    MTLResidencySetDescriptor *rsd = [MTLResidencySetDescriptor new];
    rsd.initialCapacity = 16;
    NSError *err = nil;
    id<MTLResidencySet> rset = [dev newResidencySetWithDescriptor:rsd error:&err];
    assert(rset && !err);
    [rset addAllocation:vbuf];
    [rset addAllocation:xbuf];
    [rset addAllocation:cbuf];
    [rset addAllocation:rt4];
    [rset addAllocation:rb4];
    [rset commit];
    [rset requestResidency];

    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, rset, 16, 0);
    assert(q4 != NULL);

    /* Pre-build reusable Metal 4 batch command stream for 16,000 draws */
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 2 * 1024 * 1024);
    {
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt4);
        rp->colors[0].load_action = MTLLoadActionClear; rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_r = 0.02; rp->colors[0].clear_g = 0.02; rp->colors[0].clear_b = 0.02; rp->colors[0].clear_a = 1.0;

        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;

        DeckMTL4CmdSetBuffer *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb));
        vb->stage = DECK_MTL4_SHADER_VERTEX; vb->index = 0; vb->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
        DeckMTL4CmdSetBuffer *xb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*xb));
        xb->stage = DECK_MTL4_SHADER_VERTEX; xb->index = 1; xb->buffer_handle = DECK_MTL4_OBJ_HANDLE(xbuf);
        DeckMTL4CmdSetBuffer *fb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*fb));
        fb->stage = DECK_MTL4_SHADER_FRAGMENT; fb->index = 0; fb->buffer_handle = DECK_MTL4_OBJ_HANDLE(cbuf);

        int psoHist[16] = {0};
        for (int d = 0; d < NDRAWS; d++) {
            int p = d & 15; /* All 16 distinct PSOs exercised equally */
            psoHist[p]++;
            uint64_t off = (uint64_t)(d & 255) * 16u;
            DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
            sp->pso = DECK_MTL4_OBJ_HANDLE(psos[p]);
            DeckMTL4CmdSetBufferOffset *xo = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER_OFFSET, sizeof(*xo));
            xo->stage = DECK_MTL4_SHADER_VERTEX; xo->index = 1; xo->offset = off;
            DeckMTL4CmdSetBufferOffset *co = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER_OFFSET, sizeof(*co));
            co->stage = DECK_MTL4_SHADER_FRAGMENT; co->index = 0; co->offset = off;
            DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
            dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
        }
        for (int i = 0; i < 16; i++) assert(psoHist[i] == NDRAWS / 16);
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    double m3_cpu[64], m3_gpu[64], m3_wall[64];
    double m4_cpu[64], m4_gpu[64], m4_wall[64];

    for (int r = -WARMUP; r < ITERS; r++) {
        for (int j = 0; j < 2; j++) {
            int run_m4 = ((r & 1) ^ j);
            if (!run_m4) {
                @autoreleasepool {
                    uint64_t t0 = deck_mtl4_now_ns();
                    id<MTLCommandBuffer> cb = [q3 commandBuffer];
                    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
                    rpd.colorAttachments[0].texture = rt3;
                    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
                    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
                    rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.02, 0.02, 0.02, 1.0);
                    id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
                    [re setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
                    [re setVertexBuffer:vbuf offset:0 atIndex:0];
                    [re setVertexBuffer:xbuf offset:0 atIndex:1];
                    [re setFragmentBuffer:cbuf offset:0 atIndex:0];
                    for (int d = 0; d < NDRAWS; d++) {
                        int p = d & 15;
                        NSUInteger off = (NSUInteger)(d & 255) * 16u;
                        [re setRenderPipelineState:psos[p]];
                        [re setVertexBufferOffset:off atIndex:1];
                        [re setFragmentBufferOffset:off atIndex:0];
                        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                    }
                    [re updateFence:fence3 afterStages:MTLRenderStageFragment];
                    [re endEncoding];
                    [cb commit];
                    uint64_t t1 = deck_mtl4_now_ns();
                    [cb waitUntilCompleted];
                    uint64_t t2 = deck_mtl4_now_ns();
                    assert(cb.status == MTLCommandBufferStatusCompleted);
                    if (r >= 0) {
                        m3_cpu[r]  = (double)(t1 - t0) / 1e6;
                        m3_gpu[r]  = (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
                        m3_wall[r] = (double)(t2 - t0) / 1e6;
                    }
                }
            } else {
                DeckMTL4BatchReq req = {0};
                req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
                req.cmds_bytes = (uint64_t)bb.used;
                req.flags = DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
                deck_mtl4_queue_reset_stats(q4);
                uint64_t t0 = deck_mtl4_now_ns();
                assert(deck_mtl4_execute_batch(q4, &req) == 1);
                uint64_t t2 = deck_mtl4_now_ns();
                DeckMTL4Stats st = {0};
                deck_mtl4_queue_get_stats(q4, &st);
                DeckMTL4BatchReq greq = {0};
                greq.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
                greq.cmds_bytes = (uint64_t)bb.used;
                greq.flags = DECK_MTL4_BATCH_FLAG_MEASURE_GPU | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
                assert(deck_mtl4_execute_batch(q4, &greq) == 1);
                if (r >= 0) {
                    m4_cpu[r]  = (double)st.total_cpu_encode_ns / 1e6;
                    m4_gpu[r]  = (greq.out_gpu_end_s - greq.out_gpu_start_s) * 1000.0;
                    m4_wall[r] = (double)(t2 - t0) / 1e6;
                }
            }
        }
    }

    /* Verify rendered pixels match byte-for-byte between Metal 3 and Metal 4 */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:rt3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                 sourceSize:MTLSizeMake(W,H,1) toBuffer:rb3 destinationOffset:0
     destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be copyFromTexture:rt4 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                 sourceSize:MTLSizeMake(W,H,1) toBuffer:rb4 destinationOffset:0
     destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be endEncoding];
        finish_mtl3(cb);
        assert(memcmp(rb3.contents, rb4.contents, W * H * 4) == 0);
    }

    qsort(m3_cpu,  ITERS, sizeof(double), cmp_double);
    qsort(m3_gpu,  ITERS, sizeof(double), cmp_double);
    qsort(m3_wall, ITERS, sizeof(double), cmp_double);
    qsort(m4_cpu,  ITERS, sizeof(double), cmp_double);
    qsort(m4_gpu,  ITERS, sizeof(double), cmp_double);
    qsort(m4_wall, ITERS, sizeof(double), cmp_double);

    int mid = ITERS / 2;
    printf("  [B1a Offset-only binds, 16k draws x 16 PSOs]\n");
    printf("    Metal 3 (median of %d): CPU=%.3f ms | GPU=%.3f ms | Wall=%.3f ms\n",
           ITERS, m3_cpu[mid], m3_gpu[mid], m3_wall[mid]);
    printf("    Metal 4 (median of %d): CPU=%.3f ms | GPU=%.3f ms | Wall=%.3f ms\n",
           ITERS, m4_cpu[mid], m4_gpu[mid], m4_wall[mid]);
    printf("    Speedup (M3 / M4):      CPU=%.2fx  | GPU=%.2fx  | Wall=%.2fx  [pixels byte-exact: YES]\n",
           m3_cpu[mid] / (m4_cpu[mid] > 1e-6 ? m4_cpu[mid] : 1e-6),
           m3_gpu[mid] / (m4_gpu[mid] > 1e-6 ? m4_gpu[mid] : 1e-6),
           m3_wall[mid] / (m4_wall[mid] > 1e-6 ? m4_wall[mid] : 1e-6));

    /* B1b: Realistic WineMetal/D3D12 full per-draw binding (PSO + 2 full buffer binds + texture + sampler) */
    {
        id<MTLRenderPipelineState> psosTex[16];
        for (int i = 0; i < 16; i++) {
            psosTex[i] = make_rpso(dev, lib, @"vs_quad", @"fs_sampled", MTLPixelFormatRGBA8Unorm,
                                   kPsoCfg[i].blend, kPsoCfg[i].op, kPsoCfg[i].srcF, kPsoCfg[i].dstF, kPsoCfg[i].mask);
        }
        id<MTLTexture> texs[4];
        id<MTLSamplerState> smps[2] = {
            make_sampler(dev, MTLSamplerMinMagFilterNearest),
            make_sampler(dev, MTLSamplerMinMagFilterLinear)
        };
        for (int t = 0; t < 4; t++) {
            texs[t] = make_tex2d(dev, 4, 4, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModeShared, MTLTextureUsageShaderRead);
            uint8_t px4[64];
            for (int k = 0; k < 16; k++) {
                px4[k*4+0] = (uint8_t)((t * 60 + k * 11) & 255);
                px4[k*4+1] = (uint8_t)((t * 40 + k * 17) & 255);
                px4[k*4+2] = (uint8_t)((200 - t * 35) & 255);
                px4[k*4+3] = 96;
            }
            [texs[t] replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:px4 bytesPerRow:16];
            [rset addAllocation:texs[t]];
        }
        TestVert qv[3] = { {-0.05f,-0.05f, 0,0}, {0.05f,-0.05f, 1,0}, {0.0f,0.05f, 0.5f,1} };
        id<MTLBuffer> qvb = [dev newBufferWithBytes:qv length:sizeof(qv) options:MTLResourceStorageModeShared];
        id<MTLBuffer> qpb = [dev newBufferWithLength:256 * sizeof(TestDrawParams) options:MTLResourceStorageModeShared];
        TestDrawParams *qpp = qpb.contents;
        for (int i = 0; i < 256; i++) {
            float gx = ((float)(i & 15) / 15.0f) * 1.6f - 0.8f;
            float gy = ((float)(i >> 4) / 15.0f) * 1.6f - 0.8f;
            qpp[i] = (TestDrawParams){ {0.9f, 0.85f, 0.8f, 0.4f}, {gx, gy, 0.9f, 0.9f} };
        }
        [rset addAllocation:qvb]; [rset addAllocation:qpb];
        [rset commit]; [rset requestResidency];

        DeckMTL4BatchBuilder bbFull;
        deck_mtl4_bb_init_heap(&bbFull, 4 * 1024 * 1024);
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt4);
        rp->colors[0].load_action = MTLLoadActionClear; rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_r = 0.02; rp->colors[0].clear_g = 0.02; rp->colors[0].clear_b = 0.02; rp->colors[0].clear_a = 1.0;
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;
        uint64_t qvbGpu = qvb.gpuAddress, qpbGpu = qpb.gpuAddress, cbGpu = cbuf.gpuAddress;
        uint64_t texIds[4], smpIds[2];
        for (int t = 0; t < 4; t++) texIds[t] = texs[t].gpuResourceID._impl;
        for (int s = 0; s < 2; s++) smpIds[s] = smps[s].gpuResourceID._impl;

        for (int d = 0; d < NDRAWS; d++) {
            int p = d & 15;
            uint64_t pOff = (uint64_t)(d & 255) * sizeof(TestDrawParams);
            uint64_t cOff = (uint64_t)(d & 255) * 16u;
            DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
            sp->pso = DECK_MTL4_OBJ_HANDLE(psosTex[p]);
            DeckMTL4CmdSetBuffer *b0 = deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b0));
            b0->stage = DECK_MTL4_SHADER_VERTEX; b0->index = 0; b0->gpu_address = qvbGpu;
            DeckMTL4CmdSetBuffer *b1 = deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b1));
            b1->stage = DECK_MTL4_SHADER_VERTEX; b1->index = 1; b1->gpu_address = qpbGpu; b1->offset = pOff;
            DeckMTL4CmdSetBuffer *b2 = deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b2));
            b2->stage = DECK_MTL4_SHADER_FRAGMENT; b2->index = 0; b2->gpu_address = cbGpu; b2->offset = cOff;
            DeckMTL4CmdSetTexture *tx = deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*tx));
            tx->stage = DECK_MTL4_SHADER_FRAGMENT; tx->index = 0; tx->resource_id = texIds[d & 3];
            DeckMTL4CmdSetSampler *sm = deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*sm));
            sm->stage = DECK_MTL4_SHADER_FRAGMENT; sm->index = 0; sm->resource_id = smpIds[d & 1];
            DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
            dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
        }
        deck_mtl4_bb_append(&bbFull, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        for (int r = -WARMUP; r < ITERS; r++) {
            for (int j = 0; j < 2; j++) {
                int run_m4 = ((r & 1) ^ j);
                if (!run_m4) {
                    @autoreleasepool {
                        uint64_t t0 = deck_mtl4_now_ns();
                        id<MTLCommandBuffer> cb = [q3 commandBuffer];
                        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
                        rpd.colorAttachments[0].texture = rt3;
                        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
                        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
                        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.02, 0.02, 0.02, 1.0);
                        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
                        [re setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
                        for (int d = 0; d < NDRAWS; d++) {
                            int p = d & 15;
                            NSUInteger pOff = (NSUInteger)(d & 255) * sizeof(TestDrawParams);
                            NSUInteger cOff = (NSUInteger)(d & 255) * 16u;
                            [re setRenderPipelineState:psosTex[p]];
                            [re setVertexBuffer:qvb offset:0 atIndex:0];
                            [re setVertexBuffer:qpb offset:pOff atIndex:1];
                            [re setFragmentBuffer:cbuf offset:cOff atIndex:0];
                            [re setFragmentTexture:texs[d & 3] atIndex:0];
                            [re setFragmentSamplerState:smps[d & 1] atIndex:0];
                            [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                        }
                        [re updateFence:fence3 afterStages:MTLRenderStageFragment];
                        [re endEncoding];
                        [cb commit];
                        uint64_t t1 = deck_mtl4_now_ns();
                        [cb waitUntilCompleted];
                        uint64_t t2 = deck_mtl4_now_ns();
                        assert(cb.status == MTLCommandBufferStatusCompleted);
                        if (r >= 0) {
                            m3_cpu[r]  = (double)(t1 - t0) / 1e6;
                            m3_gpu[r]  = (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
                            m3_wall[r] = (double)(t2 - t0) / 1e6;
                        }
                    }
                } else {
                    DeckMTL4BatchReq req = {0};
                    req.cmds_ptr = (uint64_t)(uintptr_t)bbFull.buf;
                    req.cmds_bytes = (uint64_t)bbFull.used;
                    req.flags = DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
                    deck_mtl4_queue_reset_stats(q4);
                    uint64_t t0 = deck_mtl4_now_ns();
                    assert(deck_mtl4_execute_batch(q4, &req) == 1);
                    uint64_t t2 = deck_mtl4_now_ns();
                    DeckMTL4Stats st = {0};
                    deck_mtl4_queue_get_stats(q4, &st);
                    DeckMTL4BatchReq greq = {0};
                    greq.cmds_ptr = (uint64_t)(uintptr_t)bbFull.buf;
                    greq.cmds_bytes = (uint64_t)bbFull.used;
                    greq.flags = DECK_MTL4_BATCH_FLAG_MEASURE_GPU | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
                    assert(deck_mtl4_execute_batch(q4, &greq) == 1);
                    if (r >= 0) {
                        m4_cpu[r]  = (double)st.total_cpu_encode_ns / 1e6;
                        m4_gpu[r]  = (greq.out_gpu_end_s - greq.out_gpu_start_s) * 1000.0;
                        m4_wall[r] = (double)(t2 - t0) / 1e6;
                    }
                }
            }
        }
        /* Byte-exact check for B1b */
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:rt3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                 sourceSize:MTLSizeMake(W,H,1) toBuffer:rb3 destinationOffset:0
     destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be copyFromTexture:rt4 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                 sourceSize:MTLSizeMake(W,H,1) toBuffer:rb4 destinationOffset:0
     destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be endEncoding];
        finish_mtl3(cb);
        assert(memcmp(rb3.contents, rb4.contents, W * H * 4) == 0);

        qsort(m3_cpu,  ITERS, sizeof(double), cmp_double);
        qsort(m3_gpu,  ITERS, sizeof(double), cmp_double);
        qsort(m3_wall, ITERS, sizeof(double), cmp_double);
        qsort(m4_cpu,  ITERS, sizeof(double), cmp_double);
        qsort(m4_gpu,  ITERS, sizeof(double), cmp_double);
        qsort(m4_wall, ITERS, sizeof(double), cmp_double);

        printf("  [B1b Full per-draw ArgTable binds (3 buf + tex + smp), 16k draws x 16 PSOs]\n");
        printf("    Metal 3 (median of %d): CPU=%.3f ms | GPU=%.3f ms | Wall=%.3f ms\n",
               ITERS, m3_cpu[mid], m3_gpu[mid], m3_wall[mid]);
        printf("    Metal 4 (median of %d): CPU=%.3f ms | GPU=%.3f ms | Wall=%.3f ms\n",
               ITERS, m4_cpu[mid], m4_gpu[mid], m4_wall[mid]);
        printf("    Speedup (M3 / M4):      CPU=%.2fx  | GPU=%.2fx  | Wall=%.2fx  [pixels byte-exact: YES]\n",
               m3_cpu[mid] / (m4_cpu[mid] > 1e-6 ? m4_cpu[mid] : 1e-6),
               m3_gpu[mid] / (m4_gpu[mid] > 1e-6 ? m4_gpu[mid] : 1e-6),
               m3_wall[mid] / (m4_wall[mid] > 1e-6 ? m4_wall[mid] : 1e-6));
        deck_mtl4_bb_destroy(&bbFull);
    }

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    [rset endResidency];
}

/* =========================================================================
 * BENCHMARK 2: 64 Interleaved Render + Compute/Blit Passes per Frame
 *              Metal 3 (64 fenced encoders) vs DeckMetal4Backend (32 coalesced
 *              encoders + unified stage barriers)
 * ========================================================================= */
static void bench2_64_passes_interleaved(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib, int validationMode) {
    printf("\n[Bench 2] 64 Interleaved Render+Compute/Blit Passes/Frame (16 rounds x 4 passes)%s...\n",
           validationMode ? " [MTL_DEBUG_LAYER validation mode]" : "");
    const int ROUNDS = 16; /* 16 x (1 Render + 2 Compute + 1 Blit) = 64 logical passes */
    const NSUInteger W = 256, H = 256;
    const int WARMUP = validationMode ? 1 : 5;
    const int ITERS  = validationMode ? 3 : 25;
    const MTLTextureUsage usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    id<MTLRenderPipelineState> rpso = make_rpso(dev, lib, @"vs_quad", @"fs_sampled", MTLPixelFormatRGBA8Unorm, NO, MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    id<MTLComputePipelineState> cTexToBuf = make_cpso(dev, lib, @"cs_tex_to_buf");
    id<MTLComputePipelineState> cBufToTex = make_cpso(dev, lib, @"cs_buf_to_tex");
    id<MTLSamplerState> smp = make_sampler(dev, MTLSamplerMinMagFilterNearest);

    TestVert quad[6] = { {-1,-1, 0,0}, {1,-1, 1,0}, {1,1, 1,1}, {-1,-1, 0,0}, {1,1, 1,1}, {-1,1, 0,1} };
    TestDrawParams dprm = { {0.98f, 0.99f, 0.97f, 1.0f}, {0.0f, 0.0f, 1.0f, 1.0f} };
    float modC[4] = {0.99f, 0.98f, 1.0f, 1.0f};
    uint32_t dims[4] = {(uint32_t)W, (uint32_t)H, 0, 0};

    id<MTLBuffer> vbuf = [dev newBufferWithBytes:quad length:sizeof(quad) options:MTLResourceStorageModeShared];
    id<MTLBuffer> pbuf = [dev newBufferWithBytes:&dprm length:sizeof(dprm) options:MTLResourceStorageModeShared];
    id<MTLBuffer> modBuf = [dev newBufferWithBytes:modC length:sizeof(modC) options:MTLResourceStorageModeShared];
    id<MTLBuffer> dimBuf = [dev newBufferWithBytes:dims length:sizeof(dims) options:MTLResourceStorageModeShared];

    id<MTLTexture> seedTex = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModeShared, MTLTextureUsageShaderRead);
    uint8_t *seed = malloc(W * H * 4);
    for (NSUInteger i = 0; i < W * H; i++) {
        seed[i * 4 + 0] = (uint8_t)((i * 3) & 255);
        seed[i * 4 + 1] = (uint8_t)(((i / W) * 5) & 255);
        seed[i * 4 + 2] = (uint8_t)(((i % W) ^ (i / W)) & 255);
        seed[i * 4 + 3] = 255;
    }
    [seedTex replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:seed bytesPerRow:W * 4];
    free(seed);

    /* Separate working sets for M3 and M4 */
    id<MTLTexture> rtA3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtB3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtP3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLBuffer>  mid3 = [dev newBufferWithLength:W * H * 16 options:MTLResourceStorageModePrivate];
    id<MTLBuffer>  rb3  = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    id<MTLTexture> rtA4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtB4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rtP4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLBuffer>  mid4 = [dev newBufferWithLength:W * H * 16 options:MTLResourceStorageModePrivate];
    id<MTLBuffer>  rb4  = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    id<MTLFence> fence3 = [dev newFence];

    MTLResidencySetDescriptor *rsd = [MTLResidencySetDescriptor new];
    rsd.initialCapacity = 16;
    NSError *err = nil;
    id<MTLResidencySet> rset = [dev newResidencySetWithDescriptor:rsd error:&err];
    assert(rset && !err);
    [rset addAllocation:vbuf]; [rset addAllocation:pbuf]; [rset addAllocation:modBuf];
    [rset addAllocation:dimBuf]; [rset addAllocation:seedTex];
    [rset addAllocation:rtA4]; [rset addAllocation:rtB4]; [rset addAllocation:rtP4];
    [rset addAllocation:mid4]; [rset addAllocation:rb4];
    [rset commit]; [rset requestResidency];

    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, rset, 16, 0);
    assert(q4 != NULL);

    /* Build Metal 4 batch: 16 rounds, each has 1 Render + 1 coalesced Compute/Blit encoder (32 encoders total!) */
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 128 * 1024);
    for (int k = 0; k < ROUNDS; k++) {
        id<MTLTexture> inTex = (k == 0) ? seedTex : rtP4;
        /* Pass 1: Render inTex -> rtA4 */
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rtA4);
        rp->colors[0].load_action = MTLLoadActionDontCare;
        rp->colors[0].store_action = MTLStoreActionStore;
        if (k > 0) {
            rp->wait_queue_stages = DECK_MTL4_STAGE_BLIT;
            rp->wait_before_stages = DECK_MTL4_STAGE_FRAGMENT; /* Vertex stage overlaps prior blit! */
            rp->wait_visibility = DECK_MTL4_VIS_DEVICE;
        }
        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(rpso);
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;
        DeckMTL4CmdSetBuffer *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb));
        vb->stage = DECK_MTL4_SHADER_VERTEX; vb->index = 0; vb->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
        DeckMTL4CmdSetBuffer *pb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*pb));
        pb->stage = DECK_MTL4_SHADER_VERTEX; pb->index = 1; pb->buffer_handle = DECK_MTL4_OBJ_HANDLE(pbuf);
        DeckMTL4CmdSetBuffer *mb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*mb));
        mb->stage = DECK_MTL4_SHADER_FRAGMENT; mb->index = 0; mb->buffer_handle = DECK_MTL4_OBJ_HANDLE(modBuf);
        DeckMTL4CmdSetTexture *tx = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*tx));
        tx->stage = DECK_MTL4_SHADER_FRAGMENT; tx->index = 0; tx->texture_handle = DECK_MTL4_OBJ_HANDLE(inTex);
        DeckMTL4CmdSetSampler *sm = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*sm));
        sm->stage = DECK_MTL4_SHADER_FRAGMENT; sm->index = 0; sm->sampler_handle = DECK_MTL4_OBJ_HANDLE(smp);
        DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
        dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 6; dr->instance_count = 1;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        /* Passes 2 + 3 + 4 COALESCED into ONE MTL4ComputeCommandEncoder! */
        DeckMTL4CmdBeginComputePass *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
        cp->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT;
        cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
        cp->wait_visibility = DECK_MTL4_VIS_DEVICE;

        /* Compute 1: rtA4 -> mid4 */
        DeckMTL4CmdSetPSO *cp1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*cp1));
        cp1->pso = DECK_MTL4_OBJ_HANDLE(cTexToBuf); cp1->tg_width = 8; cp1->tg_height = 8; cp1->tg_depth = 1;
        DeckMTL4CmdSetTexture *ct0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*ct0));
        ct0->index = 0; ct0->texture_handle = DECK_MTL4_OBJ_HANDLE(rtA4);
        DeckMTL4CmdSetBuffer *cb0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*cb0));
        cb0->index = 0; cb0->buffer_handle = DECK_MTL4_OBJ_HANDLE(mid4);
        DeckMTL4CmdSetBuffer *cb1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*cb1));
        cb1->index = 1; cb1->buffer_handle = DECK_MTL4_OBJ_HANDLE(dimBuf);
        DeckMTL4CmdDispatch *d1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d1));
        d1->gx = (uint32_t)(W / 8); d1->gy = (uint32_t)(H / 8); d1->gz = 1;

        /* Intra-encoder barrier: Dispatch -> Dispatch */
        DeckMTL4CmdBarrier *bar1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*bar1));
        bar1->kind = DECK_MTL4_BARRIER_INTRA_ENCODER;
        bar1->after_stages = DECK_MTL4_STAGE_DISPATCH; bar1->before_stages = DECK_MTL4_STAGE_DISPATCH;
        bar1->visibility = DECK_MTL4_VIS_DEVICE;

        /* Compute 2: mid4 -> rtB4 */
        DeckMTL4CmdSetPSO *cp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*cp2));
        cp2->pso = DECK_MTL4_OBJ_HANDLE(cBufToTex); cp2->tg_width = 8; cp2->tg_height = 8; cp2->tg_depth = 1;
        DeckMTL4CmdSetTexture *ct1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*ct1));
        ct1->index = 1; ct1->texture_handle = DECK_MTL4_OBJ_HANDLE(rtB4);
        DeckMTL4CmdDispatch *d2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d2));
        d2->gx = (uint32_t)(W / 8); d2->gy = (uint32_t)(H / 8); d2->gz = 1;

        /* Intra-encoder barrier: Dispatch -> Blit */
        DeckMTL4CmdBarrier *bar2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*bar2));
        bar2->kind = DECK_MTL4_BARRIER_INTRA_ENCODER;
        bar2->after_stages = DECK_MTL4_STAGE_DISPATCH; bar2->before_stages = DECK_MTL4_STAGE_BLIT;
        bar2->visibility = DECK_MTL4_VIS_DEVICE;

        /* Blit Copy in SAME encoder: rtB4 -> rtP4 */
        DeckMTL4CmdCopyT2T *tt = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_TEXTURE, sizeof(*tt));
        tt->src_texture = DECK_MTL4_OBJ_HANDLE(rtB4); tt->dst_texture = DECK_MTL4_OBJ_HANDLE(rtP4);
        tt->size_w = W; tt->size_h = H; tt->size_d = 1;

        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    double m3_cpu[64], m3_gpu[64], m3_wall[64];
    double m4_cpu[64], m4_gpu[64], m4_wall[64];
    DeckMTL4Stats lastSt = {0};

    for (int r = -WARMUP; r < ITERS; r++) {
        for (int j = 0; j < 2; j++) {
            int run_m4 = ((r & 1) ^ j);
            if (!run_m4) {
                @autoreleasepool {
                    uint64_t t0 = deck_mtl4_now_ns();
                    id<MTLCommandBuffer> cb = [q3 commandBuffer];
                    for (int k = 0; k < ROUNDS; k++) {
                        id<MTLTexture> inTex = (k == 0) ? seedTex : rtP3;
                        /* 1. Render */
                        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
                        rpd.colorAttachments[0].texture = rtA3;
                        rpd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
                        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
                        if (k > 0) [re waitForFence:fence3 beforeStages:MTLRenderStageVertex];
                        [re setRenderPipelineState:rpso];
                        [re setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
                        [re setVertexBuffer:vbuf offset:0 atIndex:0];
                        [re setVertexBuffer:pbuf offset:0 atIndex:1];
                        [re setFragmentBuffer:modBuf offset:0 atIndex:0];
                        [re setFragmentTexture:inTex atIndex:0];
                        [re setFragmentSamplerState:smp atIndex:0];
                        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                        [re updateFence:fence3 afterStages:MTLRenderStageFragment];
                        [re endEncoding];

                        /* 2. Compute 1 */
                        id<MTLComputeCommandEncoder> ce1 = [cb computeCommandEncoder];
                        [ce1 waitForFence:fence3];
                        [ce1 setComputePipelineState:cTexToBuf];
                        [ce1 setTexture:rtA3 atIndex:0];
                        [ce1 setBuffer:mid3 offset:0 atIndex:0];
                        [ce1 setBuffer:dimBuf offset:0 atIndex:1];
                        [ce1 dispatchThreadgroups:MTLSizeMake(W / 8, H / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                        [ce1 updateFence:fence3];
                        [ce1 endEncoding];

                        /* 3. Compute 2 */
                        id<MTLComputeCommandEncoder> ce2 = [cb computeCommandEncoder];
                        [ce2 waitForFence:fence3];
                        [ce2 setComputePipelineState:cBufToTex];
                        [ce2 setBuffer:mid3 offset:0 atIndex:0];
                        [ce2 setBuffer:dimBuf offset:0 atIndex:1];
                        [ce2 setTexture:rtB3 atIndex:1];
                        [ce2 dispatchThreadgroups:MTLSizeMake(W / 8, H / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                        [ce2 updateFence:fence3];
                        [ce2 endEncoding];

                        /* 4. Blit */
                        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
                        [be waitForFence:fence3];
                        [be copyFromTexture:rtB3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                                 sourceSize:MTLSizeMake(W,H,1) toTexture:rtP3 destinationSlice:0 destinationLevel:0
                          destinationOrigin:MTLOriginMake(0,0,0)];
                        [be updateFence:fence3];
                        [be endEncoding];
                    }
                    [cb commit];
                    uint64_t t1 = deck_mtl4_now_ns();
                    [cb waitUntilCompleted];
                    uint64_t t2 = deck_mtl4_now_ns();
                    assert(cb.status == MTLCommandBufferStatusCompleted);
                    if (r >= 0) {
                        m3_cpu[r]  = (double)(t1 - t0) / 1e6;
                        m3_gpu[r]  = (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
                        m3_wall[r] = (double)(t2 - t0) / 1e6;
                    }
                }
            } else {
                DeckMTL4BatchReq req = {0};
                req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
                req.cmds_bytes = (uint64_t)bb.used;
                req.flags = DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
                deck_mtl4_queue_reset_stats(q4);
                uint64_t t0 = deck_mtl4_now_ns();
                assert(deck_mtl4_execute_batch(q4, &req) == 1);
                uint64_t t2 = deck_mtl4_now_ns();
                deck_mtl4_queue_get_stats(q4, &lastSt);
                DeckMTL4BatchReq greq = {0};
                greq.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
                greq.cmds_bytes = (uint64_t)bb.used;
                greq.flags = DECK_MTL4_BATCH_FLAG_MEASURE_GPU | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
                assert(deck_mtl4_execute_batch(q4, &greq) == 1);
                if (r >= 0) {
                    m4_cpu[r]  = (double)lastSt.total_cpu_encode_ns / 1e6;
                    m4_gpu[r]  = (greq.out_gpu_end_s - greq.out_gpu_start_s) * 1000.0;
                    m4_wall[r] = (double)(t2 - t0) / 1e6;
                }
            }
        }
    }

    assert(lastSt.render_encoders == 16);
    assert(lastSt.compute_encoders == 16);
    assert(lastSt.intra_encoder_barriers == 32);

    /* Byte-exact verification of final pass output */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:rtP3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                 sourceSize:MTLSizeMake(W,H,1) toBuffer:rb3 destinationOffset:0
     destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be copyFromTexture:rtP4 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                 sourceSize:MTLSizeMake(W,H,1) toBuffer:rb4 destinationOffset:0
     destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be endEncoding];
        finish_mtl3(cb);
        assert(memcmp(rb3.contents, rb4.contents, W * H * 4) == 0);
    }

    qsort(m3_cpu,  ITERS, sizeof(double), cmp_double);
    qsort(m3_gpu,  ITERS, sizeof(double), cmp_double);
    qsort(m3_wall, ITERS, sizeof(double), cmp_double);
    qsort(m4_cpu,  ITERS, sizeof(double), cmp_double);
    qsort(m4_gpu,  ITERS, sizeof(double), cmp_double);
    qsort(m4_wall, ITERS, sizeof(double), cmp_double);

    int mid = ITERS / 2;
    printf("  Encoders/frame: M3=64 (64 fence pairs) vs M4=%llu (16 render + 16 coalesced compute/blit, 32 intra-barriers)\n",
           (unsigned long long)(lastSt.render_encoders + lastSt.compute_encoders));
    printf("  Metal 3 (median of %d): CPU=%.3f ms | GPU=%.3f ms | Wall=%.3f ms\n",
           ITERS, m3_cpu[mid], m3_gpu[mid], m3_wall[mid]);
    printf("  Metal 4 (median of %d): CPU=%.3f ms | GPU=%.3f ms | Wall=%.3f ms\n",
           ITERS, m4_cpu[mid], m4_gpu[mid], m4_wall[mid]);
    printf("  Speedup (M3 / M4):      CPU=%.2fx  | GPU=%.2fx  | Wall=%.2fx  [pixels byte-exact: YES]\n",
           m3_cpu[mid] / (m4_cpu[mid] > 1e-6 ? m4_cpu[mid] : 1e-6),
           m3_gpu[mid] / (m4_gpu[mid] > 1e-6 ? m4_gpu[mid] : 1e-6),
           m3_wall[mid] / (m4_wall[mid] > 1e-6 ? m4_wall[mid] : 1e-6));

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    [rset endResidency];
}

/* =========================================================================
 * TEST 7: Native Metal 4 Indirect Draw / Indexed Indirect / Indirect Dispatch
 * ========================================================================= */
static void test7_indirect_draw_and_dispatch(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib) {
    printf("[Test 7] Native Metal 4 Indirect Draw / Indexed Indirect / Indirect Dispatch vs Metal 3...\n");
    const NSUInteger W = 128, H = 128;
    const size_t OUT_WORDS = 2048;

    id<MTLRenderPipelineState> rpso = make_rpso(dev, lib, @"vs_quad", @"fs_solid", MTLPixelFormatRGBA8Unorm, NO,
                                                MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    id<MTLRenderPipelineState> rpsoBlend = make_rpso(dev, lib, @"vs_quad", @"fs_solid", MTLPixelFormatRGBA8Unorm, YES,
                                                     MTLBlendOperationAdd, MTLBlendFactorSourceAlpha, MTLBlendFactorOneMinusSourceAlpha, MTLColorWriteMaskAll);
    id<MTLComputePipelineState> cBuild = make_cpso(dev, lib, @"cs_build_indirect");
    id<MTLComputePipelineState> cAccum = make_cpso(dev, lib, @"cs_ind_accumulate");

    TestVert verts[8] = {
        /* 0..5 for non-indexed indirect quad (left half) */
        {-0.9f, -0.8f, 0.0f, 0.0f},
        { 0.1f, -0.8f, 1.0f, 0.0f},
        { 0.1f,  0.8f, 1.0f, 1.0f},
        {-0.9f, -0.8f, 0.0f, 0.0f},
        { 0.1f,  0.8f, 1.0f, 1.0f},
        {-0.9f,  0.8f, 0.0f, 1.0f},
        /* 6..7 padding */
        { 0.0f,  0.0f, 0.0f, 0.0f},
        { 0.0f,  0.0f, 0.0f, 0.0f},
    };
    TestVert idxVerts[6] = {
        {0, 0, 0, 0}, {0, 0, 0, 0}, /* 0..1 skipped by baseVertex=2 */
        {-0.1f, -0.6f, 0.0f, 0.0f},
        { 0.85f, -0.6f, 1.0f, 0.0f},
        { 0.85f,  0.6f, 1.0f, 1.0f},
        {-0.1f,  0.6f, 0.0f, 1.0f},
    };
    uint16_t indices[6] = { 0, 1, 2, 0, 2, 3 };
    TestDrawParams prm[2] = {
        { {0.85f, 0.70f, 0.90f, 1.0f}, {0.0f, 0.0f, 1.0f, 1.0f} },
        { {0.60f, 0.95f, 0.75f, 0.65f}, {0.0f, 0.0f, 1.0f, 1.0f} },
    };
    float modC[4] = {1.0f, 0.95f, 0.9f, 1.0f};
    uint32_t cfg[4] = { 2u, 2u, 8u, 4u }; /* inst1=2, inst2=2, gx=8, gy=4 */
    uint32_t salt[4] = { 0xA5A51234u, 0, 0, 0 };

    id<MTLBuffer> vbuf = [dev newBufferWithBytes:verts length:sizeof(verts) options:MTLResourceStorageModeShared];
    id<MTLBuffer> ivbuf = [dev newBufferWithBytes:idxVerts length:sizeof(idxVerts) options:MTLResourceStorageModeShared];
    id<MTLBuffer> ibuf = [dev newBufferWithBytes:indices length:sizeof(indices) options:MTLResourceStorageModeShared];
    id<MTLBuffer> pbuf = [dev newBufferWithBytes:prm length:sizeof(prm) options:MTLResourceStorageModeShared];

    id<MTLBuffer> ind3 = [dev newBufferWithLength:256 options:MTLResourceStorageModePrivate];
    id<MTLBuffer> out3 = [dev newBufferWithLength:OUT_WORDS * 4 options:MTLResourceStorageModeShared];
    id<MTLTexture> rt3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLBuffer> rb3 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    memset(out3.contents, 0, OUT_WORDS * 4);

    id<MTLBuffer> ind4 = [dev newBufferWithLength:256 options:MTLResourceStorageModePrivate];
    id<MTLBuffer> out4 = [dev newBufferWithLength:OUT_WORDS * 4 options:MTLResourceStorageModeShared];
    id<MTLTexture> rt4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLBuffer> rb4 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    memset(out4.contents, 0, OUT_WORDS * 4);

    /* ---- Metal 3 reference ---- */
    {
        id<MTLFence> f1 = [dev newFence], f2 = [dev newFence];
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        id<MTLComputeCommandEncoder> ce1 = [cb computeCommandEncoder];
        [ce1 setComputePipelineState:cBuild];
        [ce1 setBuffer:ind3 offset:0 atIndex:0];
        [ce1 setBytes:cfg length:sizeof(cfg) atIndex:1];
        [ce1 dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        [ce1 updateFence:f1];
        [ce1 endEncoding];

        id<MTLComputeCommandEncoder> ce2 = [cb computeCommandEncoder];
        [ce2 waitForFence:f1];
        [ce2 setComputePipelineState:cAccum];
        [ce2 setBuffer:out3 offset:0 atIndex:0];
        [ce2 setBytes:salt length:sizeof(salt) atIndex:1];
        [ce2 dispatchThreadgroupsWithIndirectBuffer:ind3 indirectBufferOffset:128 threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [ce2 endEncoding];

        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = rt3;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.04, 0.06, 0.08, 1.0);
        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
        [re waitForFence:f1 beforeStages:MTLRenderStageVertex];
        [re setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
        [re setRenderPipelineState:rpso];
        [re setVertexBuffer:vbuf offset:0 atIndex:0];
        [re setVertexBuffer:pbuf offset:0 atIndex:1];
        [re setFragmentBytes:modC length:sizeof(modC) atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:ind3 indirectBufferOffset:0];

        [re setRenderPipelineState:rpsoBlend];
        [re setVertexBuffer:ivbuf offset:0 atIndex:0];
        [re setVertexBuffer:pbuf offset:sizeof(TestDrawParams) atIndex:1];
        [re drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt16
                      indexBuffer:ibuf indexBufferOffset:0 indirectBuffer:ind3 indirectBufferOffset:64];
        [re updateFence:f2 afterStages:MTLRenderStageFragment];
        [re endEncoding];

        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be waitForFence:f2];
        [be copyFromTexture:rt3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                 sourceSize:MTLSizeMake(W,H,1) toBuffer:rb3 destinationOffset:0
     destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be endEncoding];
        finish_mtl3(cb);
    }

    /* ---- Native Metal 4 execution ---- */
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 16, 0);
    assert(q4 != NULL);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 16384);

    /* Coalesced Compute pass: build indirect args -> intra-encoder barrier -> indirect dispatch */
    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(DeckMTL4CmdBeginComputePass));
    {
        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(cBuild); sp->tg_width = 1; sp->tg_height = 1; sp->tg_depth = 1;
        DeckMTL4CmdSetBuffer *b0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*b0));
        b0->index = 0; b0->buffer_handle = DECK_MTL4_OBJ_HANDLE(ind4);
        DeckMTL4CmdSetBytes *b1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*b1) + sizeof(cfg));
        b1->index = 1; b1->length = sizeof(cfg); memcpy(b1 + 1, cfg, sizeof(cfg));
        DeckMTL4CmdDispatch *d0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d0));
        d0->gx = 1; d0->gy = 1; d0->gz = 1;

        DeckMTL4CmdBarrier *bar = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*bar));
        bar->kind = DECK_MTL4_BARRIER_INTRA_ENCODER;
        bar->after_stages = DECK_MTL4_STAGE_DISPATCH; bar->before_stages = DECK_MTL4_STAGE_DISPATCH;
        bar->visibility = DECK_MTL4_VIS_DEVICE;

        DeckMTL4CmdSetPSO *sp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp2));
        sp2->pso = DECK_MTL4_OBJ_HANDLE(cAccum); sp2->tg_width = 8; sp2->tg_height = 8; sp2->tg_depth = 1;
        DeckMTL4CmdSetBuffer *ob = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*ob));
        ob->index = 0; ob->buffer_handle = DECK_MTL4_OBJ_HANDLE(out4);
        DeckMTL4CmdSetBytes *sb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*sb) + sizeof(salt));
        sb->index = 1; sb->length = sizeof(salt); memcpy(sb + 1, salt, sizeof(salt));
        DeckMTL4CmdDispatchIndirect *di = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH_INDIRECT, sizeof(*di));
        di->indirect_buffer_handle = DECK_MTL4_OBJ_HANDLE(ind4); di->indirect_offset = 128;
    }
    deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

    /* Render pass: indirect draw + indexed indirect draw */
    {
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt4);
        rp->colors[0].load_action = MTLLoadActionClear; rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_r = 0.04; rp->colors[0].clear_g = 0.06; rp->colors[0].clear_b = 0.08; rp->colors[0].clear_a = 1.0;
        rp->wait_queue_stages = DECK_MTL4_STAGE_DISPATCH;
        rp->wait_before_stages = DECK_MTL4_STAGE_VERTEX;
        rp->wait_visibility = DECK_MTL4_VIS_DEVICE;

        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;

        DeckMTL4CmdSetPSO *sp1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp1));
        sp1->pso = DECK_MTL4_OBJ_HANDLE(rpso);
        DeckMTL4CmdSetBuffer *vb1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb1));
        vb1->stage = DECK_MTL4_SHADER_VERTEX; vb1->index = 0; vb1->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
        DeckMTL4CmdSetBuffer *pb1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*pb1));
        pb1->stage = DECK_MTL4_SHADER_VERTEX; pb1->index = 1; pb1->buffer_handle = DECK_MTL4_OBJ_HANDLE(pbuf);
        DeckMTL4CmdSetBytes *mb1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*mb1) + sizeof(modC));
        mb1->stage = DECK_MTL4_SHADER_FRAGMENT; mb1->index = 0; mb1->length = sizeof(modC); memcpy(mb1 + 1, modC, sizeof(modC));

        DeckMTL4CmdDrawIndirect *dri = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW_INDIRECT, sizeof(*dri));
        dri->primitive_type = MTLPrimitiveTypeTriangle;
        dri->indirect_buffer_handle = DECK_MTL4_OBJ_HANDLE(ind4); dri->indirect_offset = 0;

        DeckMTL4CmdSetPSO *sp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp2));
        sp2->pso = DECK_MTL4_OBJ_HANDLE(rpsoBlend);
        DeckMTL4CmdSetBuffer *vb2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb2));
        vb2->stage = DECK_MTL4_SHADER_VERTEX; vb2->index = 0; vb2->buffer_handle = DECK_MTL4_OBJ_HANDLE(ivbuf);
        DeckMTL4CmdSetBuffer *pb2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*pb2));
        pb2->stage = DECK_MTL4_SHADER_VERTEX; pb2->index = 1; pb2->buffer_handle = DECK_MTL4_OBJ_HANDLE(pbuf);
        pb2->offset = sizeof(TestDrawParams);

        DeckMTL4CmdDrawIndexedIndirect *dii = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW_INDEXED_IND, sizeof(*dii));
        dii->primitive_type = MTLPrimitiveTypeTriangle;
        dii->index_type = MTLIndexTypeUInt16;
        dii->index_buffer_handle = DECK_MTL4_OBJ_HANDLE(ibuf);
        dii->indirect_buffer_handle = DECK_MTL4_OBJ_HANDLE(ind4); dii->indirect_offset = 64;

        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));
    }
    /* Readback */
    {
        DeckMTL4CmdBeginComputePass *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
        cp->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT; cp->wait_before_stages = DECK_MTL4_STAGE_BLIT; cp->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdCopyT2B *t2b = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*t2b));
        t2b->src_texture = DECK_MTL4_OBJ_HANDLE(rt4); t2b->dst_buffer = DECK_MTL4_OBJ_HANDLE(rb4);
        t2b->size_w = W; t2b->size_h = H; t2b->size_d = 1; t2b->bytes_per_row = (uint32_t)(W * 4); t2b->bytes_per_image = (uint32_t)(W * H * 4);
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &req) == 1);

    DeckMTL4Stats st = {0};
    deck_mtl4_queue_get_stats(q4, &st);
    assert(st.indirect_draws == 2);
    assert(st.indirect_dispatches == 1);
    assert(memcmp(rb3.contents, rb4.contents, W * H * 4) == 0);
    assert(memcmp(out3.contents, out4.contents, OUT_WORDS * 4) == 0);
    assert(((const uint32_t *)out4.contents)[1024] != 0);
    uint64_t cksum = checksum_bytes(rb4.contents, W * H * 4);

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    printf("  PASS (indirect_draws=%llu, indirect_dispatches=%llu, pixels & 2048-word compute buf byte-exact, cksum=0x%016llx)\n",
           (unsigned long long)st.indirect_draws, (unsigned long long)st.indirect_dispatches, (unsigned long long)cksum);
}

/* =========================================================================
 * TEST 8: Native Metal 4 Occlusion / Visibility Queries (Reset & Accumulate)
 * ========================================================================= */
static void test8_occlusion_visibility_queries(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib) {
    printf("[Test 8] Native Metal 4 Occlusion / Visibility Queries (Counting, Boolean, Accumulate) vs Metal 3...\n");
    const NSUInteger W = 64, H = 64;

    MTLRenderPipelineDescriptor *rpd = [MTLRenderPipelineDescriptor new];
    rpd.vertexFunction = [lib newFunctionWithName:@"vs_depth_quad"];
    rpd.fragmentFunction = [lib newFunctionWithName:@"fs_depth_quad"];
    rpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    rpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    NSError *err = nil;
    id<MTLRenderPipelineState> rpso = [dev newRenderPipelineStateWithDescriptor:rpd error:&err];
    assert(rpso && !err);

    MTLDepthStencilDescriptor *dsd = [MTLDepthStencilDescriptor new];
    dsd.depthCompareFunction = MTLCompareFunctionLess;
    dsd.depthWriteEnabled = YES;
    id<MTLDepthStencilState> dss = [dev newDepthStencilStateWithDescriptor:dsd];
    assert(dss);

    typedef struct { float rect[4]; float color_z[4]; } DQParam;
    DQParam qOcc     = { {-1.0f, -1.0f,  0.0f,  1.0f}, {0.9f, 0.2f, 0.2f, 0.3f} }; /* left half, z=0.3 -> 2048 px */
    DQParam qPartial = { {-1.0f, -1.0f,  1.0f,  1.0f}, {0.2f, 0.8f, 0.3f, 0.5f} }; /* full screen behind left half -> 2048 px */
    DQParam qHidden  = { {-0.9f, -0.9f, -0.1f,  0.9f}, {0.2f, 0.2f, 0.9f, 0.8f} }; /* fully behind occluder -> 0 px */
    DQParam qFront   = { {-0.5f, -0.5f,  0.5f,  0.5f}, {0.9f, 0.9f, 0.1f, 0.1f} }; /* small center quad in front -> boolean > 0 */
    DQParam qAccum   = { { 0.0f, -1.0f,  1.0f,  1.0f}, {0.1f, 0.7f, 0.9f, 0.2f} }; /* right half in Pass 2 -> +2048 px */

    id<MTLTexture> rt3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLTexture> ds3 = make_tex2d(dev, W, H, MTLPixelFormatDepth32Float, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget);
    id<MTLBuffer> vis3 = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLBuffer> rb3  = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    memset(vis3.contents, 0, 256);

    id<MTLTexture> rt4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLTexture> ds4 = make_tex2d(dev, W, H, MTLPixelFormatDepth32Float, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget);
    id<MTLBuffer> vis4 = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLBuffer> rb4  = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    memset(vis4.contents, 0, 256);

    /* ---- Metal 3 reference (Pass 1) ---- */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = rt3;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear; rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        rp.depthAttachment.texture = ds3;
        rp.depthAttachment.loadAction = MTLLoadActionClear; rp.depthAttachment.storeAction = MTLStoreActionStore; rp.depthAttachment.clearDepth = 1.0;
        rp.visibilityResultBuffer = vis3;
        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rp];
        [re setRenderPipelineState:rpso];
        [re setDepthStencilState:dss];
        [re setViewport:(MTLViewport){0, 0, W, H, 0, 1}];

        [re setVisibilityResultMode:MTLVisibilityResultModeCounting offset:0];
        [re setVertexBytes:&qOcc length:sizeof(qOcc) atIndex:0];
        [re setFragmentBytes:&qOcc length:sizeof(qOcc) atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];

        [re setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8];
        [re setVertexBytes:&qPartial length:sizeof(qPartial) atIndex:0];
        [re setFragmentBytes:&qPartial length:sizeof(qPartial) atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];

        [re setVisibilityResultMode:MTLVisibilityResultModeCounting offset:16];
        [re setVertexBytes:&qHidden length:sizeof(qHidden) atIndex:0];
        [re setFragmentBytes:&qHidden length:sizeof(qHidden) atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];

        [re setVisibilityResultMode:MTLVisibilityResultModeBoolean offset:24];
        [re setVertexBytes:&qFront length:sizeof(qFront) atIndex:0];
        [re setFragmentBytes:&qFront length:sizeof(qFront) atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];

        [re setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
        [re endEncoding];

        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:rt3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                 sourceSize:MTLSizeMake(W,H,1) toBuffer:rb3 destinationOffset:0
     destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be endEncoding];
        finish_mtl3(cb);
    }

    /* ---- Metal 4 Pass 1 (Reset) ---- */
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 16, 0);
    assert(q4 != NULL);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 16384);
    {
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt4);
        rp->colors[0].load_action = MTLLoadActionClear; rp->colors[0].store_action = MTLStoreActionStore;
        rp->depth.texture = DECK_MTL4_OBJ_HANDLE(ds4);
        rp->depth.load_action = MTLLoadActionClear; rp->depth.store_action = MTLStoreActionStore; rp->depth.clear_depth = 1.0;
        rp->visibility_buffer = DECK_MTL4_OBJ_HANDLE(vis4);
        rp->visibility_result_type = 0; /* Reset */

        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(rpso);
        DeckMTL4CmdDSSO *ds = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_DSSO, sizeof(*ds));
        ds->dsso = DECK_MTL4_OBJ_HANDLE(dss);
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;

        DQParam qs[4] = { qOcc, qPartial, qHidden, qFront };
        uint32_t modes[4] = { MTLVisibilityResultModeCounting, MTLVisibilityResultModeCounting,
                              MTLVisibilityResultModeCounting, MTLVisibilityResultModeBoolean };
        for (int i = 0; i < 4; i++) {
            DeckMTL4CmdVisibility *vis = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VISIBILITY, sizeof(*vis));
            vis->mode = modes[i]; vis->offset = (uint64_t)i * 8u;
            DeckMTL4CmdSetBytes *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*vb) + sizeof(DQParam));
            vb->stage = DECK_MTL4_SHADER_VERTEX; vb->index = 0; vb->length = sizeof(DQParam); memcpy(vb + 1, &qs[i], sizeof(DQParam));
            DeckMTL4CmdSetBytes *fb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*fb) + sizeof(DQParam));
            fb->stage = DECK_MTL4_SHADER_FRAGMENT; fb->index = 0; fb->length = sizeof(DQParam); memcpy(fb + 1, &qs[i], sizeof(DQParam));
            DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
            dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 6; dr->instance_count = 1;
        }
        DeckMTL4CmdVisibility *voff = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VISIBILITY, sizeof(*voff));
        voff->mode = MTLVisibilityResultModeDisabled;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4CmdBeginComputePass *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
        cp->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT; cp->wait_before_stages = DECK_MTL4_STAGE_BLIT; cp->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdCopyT2B *t2b = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*t2b));
        t2b->src_texture = DECK_MTL4_OBJ_HANDLE(rt4); t2b->dst_buffer = DECK_MTL4_OBJ_HANDLE(rb4);
        t2b->size_w = W; t2b->size_h = H; t2b->size_d = 1; t2b->bytes_per_row = (uint32_t)(W * 4); t2b->bytes_per_image = (uint32_t)(W * H * 4);
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf; req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &req) == 1);

    const uint64_t *v3 = (const uint64_t *)vis3.contents;
    const uint64_t *v4 = (const uint64_t *)vis4.contents;
    assert(v4[0] == v3[0] && v4[0] == (W / 2) * H);
    assert(v4[1] == v3[1] && v4[1] == (W / 2) * H);
    assert(v4[2] == 0 && v3[2] == 0);
    assert((v4[3] != 0) && (v3[3] != 0));
    assert(memcmp(rb3.contents, rb4.contents, W * H * 4) == 0);

    /* ---- Metal 4 Pass 2: MTLVisibilityResultTypeAccumulate into slot 1 ---- */
    uint64_t slot1_before = v4[1];
    deck_mtl4_bb_reset(&bb);
    {
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt4);
        rp->colors[0].load_action = MTLLoadActionLoad; rp->colors[0].store_action = MTLStoreActionStore;
        rp->depth.texture = DECK_MTL4_OBJ_HANDLE(ds4);
        rp->depth.load_action = MTLLoadActionLoad; rp->depth.store_action = MTLStoreActionStore;
        rp->visibility_buffer = DECK_MTL4_OBJ_HANDLE(vis4);
        rp->visibility_result_type = 1; /* MTLVisibilityResultTypeAccumulate */

        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(rpso);
        DeckMTL4CmdDSSO *ds = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_DSSO, sizeof(*ds));
        ds->dsso = DECK_MTL4_OBJ_HANDLE(dss);
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;

        DeckMTL4CmdVisibility *vis = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VISIBILITY, sizeof(*vis));
        vis->mode = MTLVisibilityResultModeCounting; vis->offset = 8;
        DeckMTL4CmdSetBytes *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*vb) + sizeof(DQParam));
        vb->stage = DECK_MTL4_SHADER_VERTEX; vb->index = 0; vb->length = sizeof(DQParam); memcpy(vb + 1, &qAccum, sizeof(DQParam));
        DeckMTL4CmdSetBytes *fb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*fb) + sizeof(DQParam));
        fb->stage = DECK_MTL4_SHADER_FRAGMENT; fb->index = 0; fb->length = sizeof(DQParam); memcpy(fb + 1, &qAccum, sizeof(DQParam));
        DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
        dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 6; dr->instance_count = 1;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));
    }
    memset(&req, 0, sizeof(req));
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf; req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &req) == 1);

    /* Right half drawn at z=0.2 in front of z=0.5 (all except center qFront at z=0.1) -> strictly > slot1_before */
    assert(v4[0] == v3[0]); /* untouched */
    assert(v4[2] == 0);     /* untouched */
    assert(v4[1] > slot1_before && v4[1] <= slot1_before + (W / 2) * H);

    DeckMTL4Stats st = {0};
    deck_mtl4_queue_get_stats(q4, &st);
    assert(st.visibility_queries == 5);

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    printf("  PASS (exact counts: occ=%llu partial=%llu hidden=%llu bool=%llu, accum=%llu->%llu, pixels byte-exact)\n",
           (unsigned long long)v4[0], (unsigned long long)slot1_before, (unsigned long long)v4[2],
           (unsigned long long)v4[3], (unsigned long long)slot1_before, (unsigned long long)v4[1]);
}

/* =========================================================================
 * TEST 9: Native Metal 4 MSAA 4x Hardware Resolve + Multi-Rect Scissor Clear
 * ========================================================================= */
static void test9_msaa4x_resolve_and_rect_clear(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib) {
    printf("[Test 9] Native Metal 4 MSAA 4x Color+Depth Resolve & Multi-Rect Clear vs Metal 3...\n");
    const NSUInteger W = 128, H = 128;
    NSError *err = nil;

    /* 4x MSAA PSO */
    MTLRenderPipelineDescriptor *mpd = [MTLRenderPipelineDescriptor new];
    mpd.vertexFunction = [lib newFunctionWithName:@"vs_msaa_tri"];
    mpd.fragmentFunction = [lib newFunctionWithName:@"fs_msaa_tri"];
    mpd.rasterSampleCount = 4;
    mpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    mpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    id<MTLRenderPipelineState> msaaPso = [dev newRenderPipelineStateWithDescriptor:mpd error:&err];
    assert(msaaPso && !err);

    /* 1x Rect-Clear PSO */
    MTLRenderPipelineDescriptor *cpd = [MTLRenderPipelineDescriptor new];
    cpd.vertexFunction = [lib newFunctionWithName:@"vs_rect_clear"];
    cpd.fragmentFunction = [lib newFunctionWithName:@"fs_rect_clear"];
    cpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> clearPso = [dev newRenderPipelineStateWithDescriptor:cpd error:&err];
    assert(clearPso && !err);

    MTLDepthStencilDescriptor *dsd = [MTLDepthStencilDescriptor new];
    dsd.depthCompareFunction = MTLCompareFunctionLess;
    dsd.depthWriteEnabled = YES;
    id<MTLDepthStencilState> dss = [dev newDepthStencilStateWithDescriptor:dsd];

    /* Diagonal triangles producing true partial MSAA coverage */
    float tris[9 * 4] = {
        -0.95f, -0.85f, 0.4f, 1.0f,   0.85f, -0.35f, 0.4f, 1.0f,  -0.15f,  0.92f, 0.4f, 1.0f,
        -0.70f,  0.75f, 0.2f, 1.0f,   0.92f,  0.65f, 0.2f, 1.0f,   0.10f, -0.88f, 0.2f, 1.0f,
        -0.40f, -0.40f, 0.6f, 1.0f,   0.45f, -0.10f, 0.6f, 1.0f,   0.05f,  0.55f, 0.6f, 1.0f,
    };
    float cols[3][4] = {
        {0.92f, 0.28f, 0.16f, 1.0f},
        {0.18f, 0.82f, 0.90f, 1.0f},
        {0.95f, 0.85f, 0.20f, 1.0f},
    };
    typedef struct { uint64_t x, y, w, h; float rgba[4]; } ClearRect;
    ClearRect rects[3] = {
        {  8,  8, 24, 24, {1.0f, 0.0f, 0.0f, 1.0f} },
        { 48, 32, 32, 20, {0.0f, 1.0f, 0.0f, 1.0f} },
        { 88, 80, 28, 32, {0.0f, 0.25f, 1.0f, 1.0f} },
    };
    id<MTLBuffer> vbuf = [dev newBufferWithBytes:tris length:sizeof(tris) options:MTLResourceStorageModeShared];

    MTLTextureDescriptor *msaaColorDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
    msaaColorDesc.textureType = MTLTextureType2DMultisample; msaaColorDesc.sampleCount = 4;
    msaaColorDesc.storageMode = MTLStorageModePrivate; msaaColorDesc.usage = MTLTextureUsageRenderTarget;

    MTLTextureDescriptor *msaaDepthDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:W height:H mipmapped:NO];
    msaaDepthDesc.textureType = MTLTextureType2DMultisample; msaaDepthDesc.sampleCount = 4;
    msaaDepthDesc.storageMode = MTLStorageModePrivate; msaaDepthDesc.usage = MTLTextureUsageRenderTarget;

    id<MTLTexture> msC3 = [dev newTextureWithDescriptor:msaaColorDesc];
    id<MTLTexture> msD3 = [dev newTextureWithDescriptor:msaaDepthDesc];
    id<MTLTexture> resC3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLTexture> resD3 = make_tex2d(dev, W, H, MTLPixelFormatDepth32Float, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLBuffer> rbC3 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> rbD3 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    id<MTLTexture> msC4 = [dev newTextureWithDescriptor:msaaColorDesc];
    id<MTLTexture> msD4 = [dev newTextureWithDescriptor:msaaDepthDesc];
    id<MTLTexture> resC4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLTexture> resD4 = make_tex2d(dev, W, H, MTLPixelFormatDepth32Float, 1, MTLStorageModePrivate, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    id<MTLBuffer> rbC4 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> rbD4 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    /* ---- Metal 3 reference ---- */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        MTLRenderPassDescriptor *rp1 = [MTLRenderPassDescriptor renderPassDescriptor];
        rp1.colorAttachments[0].texture = msC3;
        rp1.colorAttachments[0].resolveTexture = resC3;
        rp1.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp1.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        rp1.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.05, 0.08, 1.0);
        rp1.depthAttachment.texture = msD3;
        rp1.depthAttachment.resolveTexture = resD3;
        rp1.depthAttachment.depthResolveFilter = MTLMultisampleDepthResolveFilterMin;
        rp1.depthAttachment.loadAction = MTLLoadActionClear;
        rp1.depthAttachment.storeAction = MTLStoreActionMultisampleResolve;
        rp1.depthAttachment.clearDepth = 1.0;

        id<MTLRenderCommandEncoder> re1 = [cb renderCommandEncoderWithDescriptor:rp1];
        [re1 setRenderPipelineState:msaaPso];
        [re1 setDepthStencilState:dss];
        [re1 setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
        for (int t = 0; t < 3; t++) {
            [re1 setVertexBuffer:vbuf offset:(NSUInteger)t * 12 * sizeof(float) atIndex:0];
            [re1 setFragmentBytes:cols[t] length:16 atIndex:0];
            [re1 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [re1 endEncoding];

        /* Pass 2: Multi-Rect Clear on resC3 (preserving resolved anti-aliased pixels outside rects) */
        MTLRenderPassDescriptor *rp2 = [MTLRenderPassDescriptor renderPassDescriptor];
        rp2.colorAttachments[0].texture = resC3;
        rp2.colorAttachments[0].loadAction = MTLLoadActionLoad;
        rp2.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> re2 = [cb renderCommandEncoderWithDescriptor:rp2];
        [re2 setRenderPipelineState:clearPso];
        [re2 setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
        for (int i = 0; i < 3; i++) {
            [re2 setScissorRect:(MTLScissorRect){(NSUInteger)rects[i].x, (NSUInteger)rects[i].y, (NSUInteger)rects[i].w, (NSUInteger)rects[i].h}];
            [re2 setFragmentBytes:rects[i].rgba length:16 atIndex:0];
            [re2 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [re2 endEncoding];

        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:resC3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(W,H,1)
                   toBuffer:rbC3 destinationOffset:0 destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be copyFromTexture:resD3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(W,H,1)
                   toBuffer:rbD3 destinationOffset:0 destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be endEncoding];
        finish_mtl3(cb);
    }

    /* ---- Native Metal 4 execution ---- */
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 16, 0);
    assert(q4 != NULL);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 16384);
    {
        DeckMTL4CmdBeginRenderPass *rp1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp1));
        rp1->colors[0].texture = DECK_MTL4_OBJ_HANDLE(msC4);
        rp1->colors[0].resolve_texture = DECK_MTL4_OBJ_HANDLE(resC4);
        rp1->colors[0].load_action = MTLLoadActionClear;
        rp1->colors[0].store_action = MTLStoreActionMultisampleResolve;
        rp1->colors[0].clear_r = 0.05; rp1->colors[0].clear_g = 0.05; rp1->colors[0].clear_b = 0.08; rp1->colors[0].clear_a = 1.0;
        rp1->depth.texture = DECK_MTL4_OBJ_HANDLE(msD4);
        rp1->depth.resolve_texture = DECK_MTL4_OBJ_HANDLE(resD4);
        rp1->depth.resolve_filter = MTLMultisampleDepthResolveFilterMin;
        rp1->depth.load_action = MTLLoadActionClear;
        rp1->depth.store_action = MTLStoreActionMultisampleResolve;
        rp1->depth.clear_depth = 1.0;

        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(msaaPso);
        DeckMTL4CmdDSSO *ds = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_DSSO, sizeof(*ds));
        ds->dsso = DECK_MTL4_OBJ_HANDLE(dss);
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;

        for (int t = 0; t < 3; t++) {
            DeckMTL4CmdSetBuffer *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb));
            vb->stage = DECK_MTL4_SHADER_VERTEX; vb->index = 0; vb->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
            vb->offset = (uint64_t)t * 12u * sizeof(float);
            DeckMTL4CmdSetBytes *fb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*fb) + 16);
            fb->stage = DECK_MTL4_SHADER_FRAGMENT; fb->index = 0; fb->length = 16; memcpy(fb + 1, cols[t], 16);
            DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
            dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
        }
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        /* Pass 2: Multi-Rect Clear on resC4 */
        DeckMTL4CmdBeginRenderPass *rp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp2));
        rp2->colors[0].texture = DECK_MTL4_OBJ_HANDLE(resC4);
        rp2->colors[0].load_action = MTLLoadActionLoad; rp2->colors[0].store_action = MTLStoreActionStore;
        rp2->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT;
        rp2->wait_before_stages = DECK_MTL4_STAGE_FRAGMENT;
        rp2->wait_visibility = DECK_MTL4_VIS_DEVICE;

        DeckMTL4CmdSetPSO *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*cp));
        cp->pso = DECK_MTL4_OBJ_HANDLE(clearPso);
        DeckMTL4CmdViewport *vp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp2));
        vp2->width = W; vp2->height = H; vp2->zfar = 1.0;

        for (int i = 0; i < 3; i++) {
            DeckMTL4CmdScissor *sc = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SCISSOR, sizeof(*sc));
            sc->x = rects[i].x; sc->y = rects[i].y; sc->width = rects[i].w; sc->height = rects[i].h;
            DeckMTL4CmdSetBytes *fb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*fb) + 16);
            fb->stage = DECK_MTL4_SHADER_FRAGMENT; fb->index = 0; fb->length = 16; memcpy(fb + 1, rects[i].rgba, 16);
            DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
            dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
        }
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        /* Readback */
        DeckMTL4CmdBeginComputePass *bc = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*bc));
        bc->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT; bc->wait_before_stages = DECK_MTL4_STAGE_BLIT; bc->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdCopyT2B *tc = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*tc));
        tc->src_texture = DECK_MTL4_OBJ_HANDLE(resC4); tc->dst_buffer = DECK_MTL4_OBJ_HANDLE(rbC4);
        tc->size_w = W; tc->size_h = H; tc->size_d = 1; tc->bytes_per_row = (uint32_t)(W * 4); tc->bytes_per_image = (uint32_t)(W * H * 4);
        DeckMTL4CmdCopyT2B *td = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*td));
        td->src_texture = DECK_MTL4_OBJ_HANDLE(resD4); td->dst_buffer = DECK_MTL4_OBJ_HANDLE(rbD4);
        td->size_w = W; td->size_h = H; td->size_d = 1; td->bytes_per_row = (uint32_t)(W * 4); td->bytes_per_image = (uint32_t)(W * H * 4);
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf; req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &req) == 1);

    DeckMTL4Stats st = {0};
    deck_mtl4_queue_get_stats(q4, &st);
    assert(st.msaa_resolves == 1);
    assert(memcmp(rbC3.contents, rbC4.contents, W * H * 4) == 0);
    assert(memcmp(rbD3.contents, rbD4.contents, W * H * 4) == 0);

    /* Confirm clear rects hit exact RGBA and partial MSAA anti-aliased edge texels exist */
    const uint8_t *px = (const uint8_t *)rbC4.contents;
    const uint8_t *pRed = px + (16 * W + 16) * 4;
    const uint8_t *pGrn = px + (40 * W + 60) * 4;
    assert(pRed[0] == 255 && pRed[1] == 0 && pRed[2] == 0);
    assert(pGrn[0] == 0 && pGrn[1] == 255 && pGrn[2] == 0);
    int aa_edges = 0;
    for (NSUInteger i = 0; i < W * H; i++) {
        uint8_t r = px[i * 4 + 0];
        if (r > 20 && r < 220 && r != 46 && r != 235) aa_edges++;
    }
    assert(aa_edges > 50);

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    printf("  PASS (MSAA 4x color+depth resolve & 3 rect clears byte-exact vs M3, aa_edge_px=%d)\n", aa_edges);
}

/* =========================================================================
 * TEST 10: Segmented Metal 4 -> External Metal 3/FX Callback -> Metal 4
 * ========================================================================= */
typedef struct Test10SegCtx {
    __unsafe_unretained id<MTLCommandQueue> q3;
    __unsafe_unretained id<MTLComputePipelineState> cpso2;
    __unsafe_unretained id<MTLTexture> inTex;
    __unsafe_unretained id<MTLTexture> outTex;
    float weights[4];
    NSUInteger w, h;
    int invoked;
    __unsafe_unretained id<MTLEvent> reverse;
    id<MTLCommandBuffer> submitted;
    int *sharedObserved;
    uint64_t waitValue, signalValue;
    BOOL signalCPU, verifyM3;
    dispatch_semaphore_t receipt;
} Test10SegCtx;

static int test10_mtl3_callback(void *user_ctx, void *sync_event_obj, uint64_t wait_val, uint64_t sig_val) {
    Test10SegCtx *ctx = (Test10SegCtx *)user_ctx;
    id<MTLEvent> ev = (__bridge id<MTLEvent>)sync_event_obj;
    if (*ctx->sharedObserved < 0)
        *ctx->sharedObserved = [ev respondsToSelector:@selector(signaledValue)];
    ctx->waitValue = wait_val;
    ctx->signalValue = sig_val;
    @autoreleasepool {
        id<MTLCommandBuffer> cb3 = [ctx->q3 commandBuffer];
        if (!cb3) return 0;
        [cb3 encodeWaitForEvent:ev value:wait_val];
        id<MTLComputeCommandEncoder> ce = [cb3 computeCommandEncoder];
        if (!ce) return 0;
        [ce setComputePipelineState:ctx->cpso2];
        [ce setTexture:ctx->inTex atIndex:0];
        [ce setTexture:ctx->outTex atIndex:1];
        [ce setBytes:ctx->weights length:sizeof(ctx->weights) atIndex:0];
        [ce dispatchThreadgroups:MTLSizeMake(ctx->w / 8, ctx->h / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [ce endEncoding];
        /* Preserve the shared CPU timeline before publishing a GPU-only
         * dependency. The following M4 commit signals the next shared value. */
        if (ctx->signalCPU) [cb3 encodeSignalEvent:ev value:sig_val];
        [cb3 encodeSignalEvent:ctx->reverse ?: ev value:sig_val];
        if (ctx->verifyM3) ctx->receipt = deck_mtl4_track_m3(cb3);
#if !__has_feature(objc_arc)
        [cb3 retain]; /* outlive this callback's pool until next reference */
#endif
        ctx->submitted = cb3;
        [cb3 commit];
    }
    ctx->invoked++;
    return 1;
}

static int test10_submit(DeckMTL4Queue *q, const void *ptr, size_t bytes, uint32_t flags,
                         id<MTLEvent> wait, uint64_t w, id<MTLEvent> signal, uint64_t s, Test10SegCtx *verify) {
    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uintptr_t)ptr;
    req.cmds_bytes = bytes;
    req.flags = flags | DECK_MTL4_BATCH_FLAG_COALESCE_CS | DECK_MTL4_BATCH_FLAG_PREVALIDATED;
    DeckMTL4CommitPreparedReq commit = {0};
    if (!deck_mtl4_execute_batch_impl(q, &req, &commit.prepared_token) || !commit.prepared_token) {
        printf("PREPARE_FAILED signal=%llu reason=%u op=%u\n", s, req.out_fallback_reason, req.out_unsupported_op);
        return 0;
    }
    if (flags & DECK_MTL4_BATCH_FLAG_VERIFY_PRODUCER)
        commit.flags |= DECK_MTL4_COMMIT_FLAG_VERIFY_PRODUCER;
    commit.wait_event_handle = DECK_MTL4_OBJ_HANDLE(wait);
    commit.wait_value = w;
    commit.signal_event_handle = DECK_MTL4_OBJ_HANDLE(signal);
    commit.signal_value = s;
    if (verify)
        return deck_mtl4_commit_after_m3(q, &commit, verify->submitted, verify->receipt,
                                         (id<MTLSharedEvent>)(verify->signalCPU ? signal : wait), 10000);
    return deck_mtl4_commit_prepared(q, &commit);
}

static unsigned test10_compare(const char *stage, const uint8_t *ref, const uint8_t *mixed, size_t bytes) {
    unsigned diff = 0;
    size_t first = bytes;
    for (size_t i = 0; i < bytes; i += 4) {
        if (memcmp(ref + i, mixed + i, 4)) {
            if (!diff) first = i;
            diff++;
        }
    }
    printf("STAGE name=%s ref=%016llx mixed=%016llx diff_pixels=%u", stage,
           checksum_bytes(ref, bytes), checksum_bytes(mixed, bytes), diff);
    if (diff) {
        printf(" pixel=%zu expected=%02x%02x%02x%02x got=%02x%02x%02x%02x", first / 4,
               ref[first], ref[first+1], ref[first+2], ref[first+3],
               mixed[first], mixed[first+1], mixed[first+2], mixed[first+3]);
    }
    putchar('\n');
    return diff;
}

/* Only after a completed anomalous frame. Never overwrite the original readbacks
 * or submit a diagnostic copy when completion is uncertain. */
static int test10_inspect(id<MTLCommandQueue> q, id<MTLTexture> const *pairs,
                          id<MTLBuffer> ref, id<MTLBuffer> mixed) {
    const char *stages[] = { "render", "compute1", "compute2", "final" };
    NSUInteger w = pairs[0].width, h = pairs[0].height, bytes = w * h * 4;
    id<MTLBuffer> dst = [q.device newBufferWithLength:8 * bytes options:MTLResourceStorageModeShared];
    if (!dst) return 0;
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    if (!blit) return 0;
    for (unsigned i = 0; i < 8; i++) {
        [blit copyFromTexture:pairs[i] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                   sourceSize:MTLSizeMake(w,h,1) toBuffer:dst destinationOffset:i * bytes
           destinationBytesPerRow:w * 4 destinationBytesPerImage:bytes];
    }
    [blit endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted) {
        NSLog(@"Diagnostic readback failed %@", cb.error);
        return 0;
    }
    const uint8_t *data = dst.contents;
    unsigned diff = 0;
    for (unsigned i = 0; i < 4; i++)
        diff |= test10_compare(stages[i], data + 2 * i * bytes, data + (2 * i + 1) * bytes, bytes);
    diff |= test10_compare("reference-copy", data + 6 * bytes, ref.contents, bytes);
    diff |= test10_compare("mixed-copy", data + 7 * bytes, mixed.contents, bytes);
    return diff == 0;
}

static void test10_summary(const char *name, double *ms, int count) {
    if (!count) return;
    int slow = 0;
    double sum = 0;
    for (int i = 0; i < count; i++) {
        sum += ms[i];
        slow += ms[i] > 100.0;
    }
    qsort(ms, count, sizeof(double), cmp_double);
    printf("LATENCY path=%s n=%d p50_ms=%.6f p95_ms=%.6f p99_ms=%.6f max_ms=%.6f sum_ms=%.6f over100=%d\n",
           name, count, ms[(50LL * count - 1) / 100], ms[(95LL * count - 1) / 100],
           ms[(99LL * count - 1) / 100], ms[count - 1], sum, slow);
}

/* Reuse the audit's mode numbers. 0 = callback, 1/2 = one/two shared
 * events, 7/3 = one/two GPU-only events, 8 = callback with GPU-only event,
 * 9 = two shared events with an explicit CPU producer check.
 * 10/11 = only the return/forward event is GPU-only, respectively.
 * 12 = 10 plus M3 signalling the CPU timeline (one and two signal paths).
 * 13/14 = M3 completion plus timeline verification, on 12/1 respectively.
 * 15/16 = 11 plus M3 completion and timeline / timeline-only verification. */
static int test10_segmented_handoff(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib,
                                    int mode, int limit, int rotate, int series) {
    printf("[Test 10] Metal 4 -> Metal 3 -> Metal 4 (mode=%d frames=%d rotate=%d)\n", mode, limit, rotate);
    const NSUInteger W = 128, H = 128;
    const MTLTextureUsage usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    id<MTLRenderPipelineState> rpso = make_rpso(dev, lib, @"vs_quad", @"fs_sampled", MTLPixelFormatRGBA8Unorm, NO,
                                                MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    id<MTLComputePipelineState> cpso1 = make_cpso(dev, lib, @"cs_pass1");
    id<MTLComputePipelineState> cpso2 = make_cpso(dev, lib, @"cs_pass2");
    id<MTLSamplerState> smp = make_sampler(dev, MTLSamplerMinMagFilterLinear);

    id<MTLTexture> seedTex = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModeShared, MTLTextureUsageShaderRead);
    uint8_t *px = (uint8_t *)malloc(W * H * 4);
    for (NSUInteger y = 0; y < H; y++) {
        for (NSUInteger x = 0; x < W; x++) {
            size_t o = (y * W + x) * 4;
            px[o + 0] = (uint8_t)((x * 3 + y) & 255);
            px[o + 1] = (uint8_t)((y * 5 + x) & 255);
            px[o + 2] = (uint8_t)(((x ^ y) * 7) & 255);
            px[o + 3] = 255;
        }
    }
    [seedTex replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:px bytesPerRow:W * 4];
    free(px);

    TestVert quad[6] = { {-1,-1, 0,0}, {1,-1, 1,0}, {1,1, 1,1}, {-1,-1, 0,0}, {1,1, 1,1}, {-1,1, 0,1} };
    TestDrawParams dprm = { {0.95f, 0.90f, 0.85f, 1.0f}, {0.0f, 0.0f, 1.0f, 1.0f} };
    id<MTLBuffer> vbuf = [dev newBufferWithBytes:quad length:sizeof(quad) options:MTLResourceStorageModeShared];
    id<MTLBuffer> pbuf = [dev newBufferWithBytes:&dprm length:sizeof(dprm) options:MTLResourceStorageModeShared];

    id<MTLTexture> rt1_3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> mid1_3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> fx_3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> fin_3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLBuffer> rb3 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    id<MTLTexture> rt1_4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> mid1_4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> fx_4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> fin_4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLBuffer> rb4 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 16, 0);
    assert(q4 != NULL);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 16384);

    const BOOL prepared = mode != 0 && mode != 8;
    const BOOL shared = mode != 3 && mode != 7 && mode != 8 && mode != 11 && mode != 15 && mode != 16;
    const BOOL reverseShared = mode != 3 && mode != 7 && mode != 8 && mode != 10 && mode != 12 && mode != 13;
    const BOOL distinct = mode == 2 || mode == 3 || mode == 9 || mode == 10 || mode == 11 || mode == 12 || mode == 13 || mode == 15 || mode == 16;
    id<MTLSharedEvent> internal = DECK_MTL4_BORROW(q4->internal_event);
    id<MTLEvent> forward = !prepared ? internal : (shared ? [dev newSharedEvent] : [dev newEvent]);
    id<MTLEvent> reverse = distinct ? (reverseShared ? [dev newSharedEvent] : [dev newEvent]) : forward;
    uint32_t flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | (rotate ? DECK_MTL4_BATCH_FLAG_ROUND_ROBIN : 0);
    const BOOL receipt = mode == 13 || mode == 14 || mode == 15;
    if (mode == 9 || mode == 16) flags |= DECK_MTL4_BATCH_FLAG_VERIFY_PRODUCER;
    double *m3 = calloc(limit, 2 * sizeof(double));
    if (!m3 || !forward || !reverse) {
        free(m3);
        deck_mtl4_bb_destroy(&bb);
        deck_mtl4_queue_destroy(q4);
        return 1;
    }
    double *mixed = m3 + limit;
    uint64_t refs[16] = {0}, last_cksum = 0;
    int count = 0, references = 0, bad = 0, slow = 0, sharedObserved = -1;
    int m3errors = 0, waiterrors = 0, submiterrors = 0, posterrors = 0, inspectionErrors = 0;
    id<MTLCommandBuffer> previous = nil;
    const uint64_t start = deck_mtl4_now_ns();
    for (int iter = 0; iter < limit; iter++) @autoreleasepool {
        const int f = iter % 16;
        const uint64_t begin = deck_mtl4_now_ns();
        float mod1[4] = { 0.85f + 0.005f * f, 0.90f, 0.95f - 0.005f * f, 1.0f };
        float cs1[4]  = { 0.75f, 0.85f, 0.65f, 0.05f + 0.004f * f };
        float cs2[4]  = { 0.55f, 0.45f, 0.02f, 0.03f };
        float mod2[4] = { 0.92f, 0.98f, 0.88f, 1.0f };

        /* Metal 3 full reference */
        {
            id<MTLCommandBuffer> cb = [q3 commandBuffer];
            MTLRenderPassDescriptor *r1 = [MTLRenderPassDescriptor renderPassDescriptor];
            r1.colorAttachments[0].texture = rt1_3; r1.colorAttachments[0].loadAction = MTLLoadActionClear; r1.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> re1 = [cb renderCommandEncoderWithDescriptor:r1];
            [re1 setRenderPipelineState:rpso]; [re1 setViewport:(MTLViewport){0,0,W,H,0,1}];
            [re1 setVertexBuffer:vbuf offset:0 atIndex:0]; [re1 setVertexBuffer:pbuf offset:0 atIndex:1];
            [re1 setFragmentTexture:seedTex atIndex:0]; [re1 setFragmentSamplerState:smp atIndex:0];
            [re1 setFragmentBytes:mod1 length:16 atIndex:0];
            [re1 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [re1 endEncoding];

            id<MTLComputeCommandEncoder> ce1 = [cb computeCommandEncoder];
            [ce1 setComputePipelineState:cpso1]; [ce1 setTexture:rt1_3 atIndex:0]; [ce1 setTexture:mid1_3 atIndex:1];
            [ce1 setBytes:cs1 length:16 atIndex:0];
            [ce1 dispatchThreadgroups:MTLSizeMake(W/8, H/8, 1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
            [ce1 endEncoding];

            id<MTLComputeCommandEncoder> ce2 = [cb computeCommandEncoder];
            [ce2 setComputePipelineState:cpso2]; [ce2 setTexture:mid1_3 atIndex:0]; [ce2 setTexture:fx_3 atIndex:1];
            [ce2 setBytes:cs2 length:16 atIndex:0];
            [ce2 dispatchThreadgroups:MTLSizeMake(W/8, H/8, 1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
            [ce2 endEncoding];

            MTLRenderPassDescriptor *r2 = [MTLRenderPassDescriptor renderPassDescriptor];
            r2.colorAttachments[0].texture = fin_3; r2.colorAttachments[0].loadAction = MTLLoadActionClear; r2.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> re2 = [cb renderCommandEncoderWithDescriptor:r2];
            [re2 setRenderPipelineState:rpso]; [re2 setViewport:(MTLViewport){0,0,W,H,0,1}];
            [re2 setVertexBuffer:vbuf offset:0 atIndex:0]; [re2 setVertexBuffer:pbuf offset:0 atIndex:1];
            [re2 setFragmentTexture:fx_3 atIndex:0]; [re2 setFragmentSamplerState:smp atIndex:0];
            [re2 setFragmentBytes:mod2 length:16 atIndex:0];
            [re2 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [re2 endEncoding];

            id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
            [be copyFromTexture:fin_3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(W,H,1)
                       toBuffer:rb3 destinationOffset:0 destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
            [be endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            references++;
            /* Check late M3 errors after the next reference on the same queue,
             * without adding a CPU wait between the mixed passes. */
            if (cb.status != MTLCommandBufferStatusCompleted || previous.error) {
                NSLog(@"Reference or prior callback failed at iteration %d %@ %@", iter, cb.error, previous.error);
                m3errors++;
                m3[iter] = (deck_mtl4_now_ns() - begin) / 1e6;
                break;
            }
        }

        /* Segmented Metal 4 -> Metal 3 Callback -> Metal 4 */
        const uint64_t middle = deck_mtl4_now_ns();
        size_t part1, part2;
        Test10SegCtx cbCtx = { q3, cpso2, mid1_4, fx_4, {cs2[0], cs2[1], cs2[2], cs2[3]}, W, H, 0,
                              prepared ? reverse : nil, nil, &sharedObserved, 0, 0, mode == 12 || mode == 13, receipt, nil };
        deck_mtl4_bb_reset(&bb);
        {
            /* Segment 1: Render -> Compute 1 on Metal 4 */
            DeckMTL4CmdBeginRenderPass *r1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*r1));
            r1->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt1_4); r1->colors[0].load_action = MTLLoadActionClear; r1->colors[0].store_action = MTLStoreActionStore;
            DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp)); sp->pso = DECK_MTL4_OBJ_HANDLE(rpso);
            DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp)); vp->width = W; vp->height = H; vp->zfar = 1.0;
            DeckMTL4CmdSetBuffer *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb)); vb->stage = 0; vb->index = 0; vb->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
            DeckMTL4CmdSetBuffer *pb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*pb)); pb->stage = 0; pb->index = 1; pb->buffer_handle = DECK_MTL4_OBJ_HANDLE(pbuf);
            DeckMTL4CmdSetTexture *tx = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*tx)); tx->stage = 1; tx->index = 0; tx->texture_handle = DECK_MTL4_OBJ_HANDLE(seedTex);
            DeckMTL4CmdSetSampler *sm = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*sm)); sm->stage = 1; sm->index = 0; sm->sampler_handle = DECK_MTL4_OBJ_HANDLE(smp);
            DeckMTL4CmdSetBytes *mb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*mb) + 16); mb->stage = 1; mb->index = 0; mb->length = 16; memcpy(mb + 1, mod1, 16);
            DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr)); dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 6; dr->instance_count = 1;
            deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

            DeckMTL4CmdBeginComputePass *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
            cp->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT; cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH; cp->wait_visibility = DECK_MTL4_VIS_DEVICE;
            DeckMTL4CmdSetPSO *csp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*csp)); csp->pso = DECK_MTL4_OBJ_HANDLE(cpso1); csp->tg_width = 8; csp->tg_height = 8; csp->tg_depth = 1;
            DeckMTL4CmdSetTexture *t0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t0)); t0->index = 0; t0->texture_handle = DECK_MTL4_OBJ_HANDLE(rt1_4);
            DeckMTL4CmdSetTexture *t1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t1)); t1->index = 1; t1->texture_handle = DECK_MTL4_OBJ_HANDLE(mid1_4);
            DeckMTL4CmdSetBytes *cb1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*cb1) + 16); cb1->index = 0; cb1->length = 16; memcpy(cb1 + 1, cs1, 16);
            DeckMTL4CmdDispatch *d1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d1)); d1->gx = (uint32_t)(W/8); d1->gy = (uint32_t)(H/8); d1->gz = 1;
            deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

            /* Mid-frame Metal 3 / MetalFX handoff */
            part1 = bb.used;
            DeckMTL4CmdSyncCallback *scb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_SYNC_CALLBACK, sizeof(*scb));
            scb->fn_ptr = (uint64_t)(uintptr_t)&test10_mtl3_callback;
            scb->ctx_ptr = (uint64_t)(uintptr_t)&cbCtx;
            part2 = bb.used;

            /* Segment 2: Post-FX Render + Readback back on Metal 4 */
            DeckMTL4CmdBeginRenderPass *r2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*r2));
            r2->colors[0].texture = DECK_MTL4_OBJ_HANDLE(fin_4); r2->colors[0].load_action = MTLLoadActionClear; r2->colors[0].store_action = MTLStoreActionStore;
            DeckMTL4CmdSetPSO *sp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp2)); sp2->pso = DECK_MTL4_OBJ_HANDLE(rpso);
            DeckMTL4CmdViewport *vp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp2)); vp2->width = W; vp2->height = H; vp2->zfar = 1.0;
            DeckMTL4CmdSetBuffer *vb2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb2)); vb2->stage = 0; vb2->index = 0; vb2->buffer_handle = DECK_MTL4_OBJ_HANDLE(vbuf);
            DeckMTL4CmdSetBuffer *pb2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*pb2)); pb2->stage = 0; pb2->index = 1; pb2->buffer_handle = DECK_MTL4_OBJ_HANDLE(pbuf);
            DeckMTL4CmdSetTexture *tx2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*tx2)); tx2->stage = 1; tx2->index = 0; tx2->texture_handle = DECK_MTL4_OBJ_HANDLE(fx_4);
            DeckMTL4CmdSetSampler *sm2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*sm2)); sm2->stage = 1; sm2->index = 0; sm2->sampler_handle = DECK_MTL4_OBJ_HANDLE(smp);
            DeckMTL4CmdSetBytes *mb2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BYTES, sizeof(*mb2) + 16); mb2->stage = 1; mb2->index = 0; mb2->length = 16; memcpy(mb2 + 1, mod2, 16);
            DeckMTL4CmdDraw *dr2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr2)); dr2->primitive_type = MTLPrimitiveTypeTriangle; dr2->vertex_count = 6; dr2->instance_count = 1;
            deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

            DeckMTL4CmdBeginComputePass *cp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp2));
            cp2->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT; cp2->wait_before_stages = DECK_MTL4_STAGE_BLIT; cp2->wait_visibility = DECK_MTL4_VIS_DEVICE;
            DeckMTL4CmdCopyT2B *t2b = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*t2b));
            t2b->src_texture = DECK_MTL4_OBJ_HANDLE(fin_4); t2b->dst_buffer = DECK_MTL4_OBJ_HANDLE(rb4);
            t2b->size_w = W; t2b->size_h = H; t2b->size_d = 1; t2b->bytes_per_row = (uint32_t)(W * 4); t2b->bytes_per_image = (uint32_t)(W * H * 4);
            deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
        }

        const uint64_t base = 3ull * iter, before = q4->next_serial;
        int submitted, waited, safeToRead = 0;
        if (!prepared) {
            DeckMTL4BatchReq req = {0};
            req.cmds_ptr = (uintptr_t)bb.buf;
            req.cmds_bytes = bb.used;
            req.flags = flags | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            if (mode == 8) req.flags |= DECK_MTL4_BATCH_FLAG_LOCAL_HANDOFF;
            int ok = deck_mtl4_execute_batch(q4, &req);
            submitted = ok || req.out_completion_serial != 0;
            waited = ok && req.out_completion_serial == q4->next_serial && !req.out_fallback_reason;
            if (submitted && !waited) posterrors++;
            safeToRead = req.out_fallback_reason == DECK_MTL4_FB_QUEUE_FAULTED;
            if (!waited) printf("CALLBACK_FAILED iter=%d reason=%u op=%u serial=%llu\n",
                                iter, req.out_fallback_reason, req.out_unsupported_op, req.out_completion_serial);
        } else {
            submitted = test10_submit(q4, bb.buf, part1, flags, nil, 0, forward, base + 1, NULL)
                && test10_mtl3_callback(&cbCtx, (__bridge void *)forward, base + 1, base + 2)
                && test10_submit(q4, bb.buf + part2, bb.used - part2, flags, reverse, base + 2, forward, base + 3,
                                 receipt ? &cbCtx : NULL);
            waited = submitted && [internal waitUntilSignaledValue:q4->next_serial timeoutMS:10000];
        }
        const uint64_t end = deck_mtl4_now_ns();
        m3[iter] = (middle - begin) / 1e6;
        mixed[iter] = (end - middle) / 1e6;
        count++;
        DECK_MTL4_LOCAL_RELEASE(previous);
        DECK_MTL4_LOCAL_RELEASE(cbCtx.receipt);
        previous = cbCtx.submitted;
        /* A faulted wait can still have a completed, incorrect output. Only
         * inspect after the final signal, never on partial submission. */
        const BOOL complete = (waited || safeToRead)
            && q4->next_serial > before && internal.signaledValue >= q4->next_serial;
        const BOOL mismatch = complete && memcmp(rb3.contents, rb4.contents, W * H * 4);
        if (iter < 16) refs[f] = checksum_bytes(rb3.contents, W * H * 4);
        submiterrors += !submitted || (submitted && !posterrors && cbCtx.invoked != 1);
        waiterrors += submitted && (!waited || !complete);
        m3errors += previous.error != nil;
        bad += mismatch;
        slow += mixed[iter] > 100;
        if (submiterrors || waiterrors || m3errors || mismatch || mixed[iter] > 100 || m3[iter] > 100) {
            int sameAs = -1;
            unsigned diff = 0;
            if (complete) {
                const uint64_t actual = checksum_bytes(rb4.contents, W * H * 4);
                for (int i = 0; i < 16; i++) if (refs[i] == actual) sameAs = i;
                diff = test10_compare("original", rb3.contents, rb4.contents, W * H * 4);
            }
            printf("ANOM iter=%d frame=%d variant=%d elapsed=%.6f m3_ms=%.6f valid=%d expect=%llu int=%llu "
                   "shared=%d fwd=%llu rev=%llu m3_wait=%llu m3_signal=%llu status=%lu code=%ld "
                   "m3_start_s=%.9f m3_end_s=%.9f match=%d diff_pixels=%u sameAs=%d\n",
                   iter, f, mode, mixed[iter], m3[iter], complete, q4->next_serial, internal.signaledValue,
                   sharedObserved, shared ? [(id<MTLSharedEvent>)forward signaledValue] : 0,
                   reverseShared ? [(id<MTLSharedEvent>)reverse signaledValue] : 0,
                   cbCtx.waitValue, cbCtx.signalValue, (unsigned long)previous.status, (long)previous.error.code,
                   previous.GPUStartTime, previous.GPUEndTime, complete && !mismatch, diff, sameAs);
            fflush(stdout);
            if (complete && !m3errors && !submiterrors) {
                usleep(150000);
                printf("LATER iter=%d int=%llu fwd=%llu rev=%llu status=%lu code=%ld match=%d m3_start_s=%.9f m3_end_s=%.9f\n", iter,
                       internal.signaledValue, shared ? [(id<MTLSharedEvent>)forward signaledValue] : 0,
                       reverseShared ? [(id<MTLSharedEvent>)reverse signaledValue] : 0,
                       (unsigned long)previous.status, (long)previous.error.code, !memcmp(rb3.contents, rb4.contents, W * H * 4),
                       previous.GPUStartTime, previous.GPUEndTime);
                DeckMTL4FeedbackQuery dump = {.dump_ring = 1};
                deck_mtl4_queue_get_feedback(q4, &dump);
                id<MTLTexture> pairs[] = {rt1_3,rt1_4, mid1_3,mid1_4, fx_3,fx_4, fin_3,fin_4};
                if (previous.status != MTLCommandBufferStatusCompleted || !test10_inspect(q3, pairs, rb3, rb4))
                    inspectionErrors++;
            }
            if (submiterrors || waiterrors || m3errors || mismatch || inspectionErrors ||
                atomic_load_explicit(&q4->fb->faulted, memory_order_acquire)) break;
        }
        if (count == limit) last_cksum = checksum_bytes(rb4.contents, W * H * 4);
    }

    const uint64_t loopEnd = deck_mtl4_now_ns();
    int drained = deck_mtl4_queue_drain_feedback(q4, 10000, 2000);
    if (drained && previous && !submiterrors && !waiterrors && !m3errors) {
        [previous waitUntilCompleted];
        if (previous.status != MTLCommandBufferStatusCompleted) m3errors++;
    }
    DECK_MTL4_LOCAL_RELEASE(previous);
    const uint64_t drainEnd = deck_mtl4_now_ns();
    DeckMTL4Stats st = {0};
    deck_mtl4_queue_get_stats(q4, &st);
    DeckMTL4FeedbackQuery fb = {0};
    deck_mtl4_queue_get_feedback(q4, &fb);
    printf("HANDOFF variant=%d n=%d target=%d done=%llu timed=%llu stalled=%llu errors=%llu "
           "bad_pixels=%d m3errors=%d waiterrors=%d slow=%d rotate=%d submitted=%llu handoffs=%llu "
           "submiterrors=%d posterrors=%d inspection_errors=%d drained=%d faulted=%u shared=%d reverse_shared=%d loop_ms=%.6f drain_ms=%.6f\n",
           mode, count, limit, fb.batches_completed, fb.batches_gpu_timed, fb.batches_silent_stalls,
           fb.batches_gpu_errors, bad, m3errors, waiterrors, slow, rotate, st.batches_submitted,
           st.segmented_handoffs, submiterrors, posterrors, inspectionErrors, drained, fb.faulted, sharedObserved, reverseShared,
           (loopEnd - start) / 1e6, (drainEnd - loopEnd) / 1e6);
    if (series) {
        for (int b = 0; b < count; b += 64) {
            printf("SERIES %d", b);
            for (int i = b; i < b + 64 && i < count; i++) printf(" %.6f %.6f", m3[i], mixed[i]);
            putchar('\n');
        }
    }
    test10_summary("m3", m3, references);
    test10_summary("mixed", mixed, count);
    free(m3);
    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    if (count != limit || sharedObserved != shared || bad || m3errors || waiterrors || submiterrors || posterrors || inspectionErrors || !drained ||
        fb.faulted || fb.batches_gpu_errors || fb.batches_completed != 2ull * count ||
        st.batches_submitted != (prepared ? 2ull : 1ull) * count || st.segmented_handoffs != (prepared ? 0ull : (uint64_t)count))
        return 1;
    printf("  PASS (%d frames byte-exact, last_cksum=0x%016llx)\n", count, last_cksum);
    return 0;
}

/* =========================================================================
 * BENCHMARK 3: Composite 3A Frame Simulation
 *   GPU-Driven Indirect + Occlusion Queries + 4x MSAA Resolve +
 *   Multi-Rect Clear + Interleaved Compute/Blit Post-Process Chain
 * ========================================================================= */
static void bench3_aaa_frame_simulation(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib, int validationMode) {
    printf("\n[Bench 3] Composite 3A Frame (Indirect + Occlusion + MSAA 4x Resolve + Interleaved Compute/Blit)%s...\n",
           validationMode ? " [MTL_DEBUG_LAYER validation mode]" : "");
    const NSUInteger W = 256, H = 256;
    const int WARMUP = validationMode ? 1 : 4;
    const int ITERS  = validationMode ? 3 : 21;
    const int N_IND_DRAWS = 64;
    const int N_POST_ROUNDS = 8;
    NSError *err = nil;

    MTLRenderPipelineDescriptor *mpd = [MTLRenderPipelineDescriptor new];
    mpd.vertexFunction = [lib newFunctionWithName:@"vs_quad"];
    mpd.fragmentFunction = [lib newFunctionWithName:@"fs_solid"];
    mpd.rasterSampleCount = 4;
    mpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    mpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    id<MTLRenderPipelineState> msaaPso = [dev newRenderPipelineStateWithDescriptor:mpd error:&err];
    assert(msaaPso && !err);

    MTLRenderPipelineDescriptor *cpd = [MTLRenderPipelineDescriptor new];
    cpd.vertexFunction = [lib newFunctionWithName:@"vs_rect_clear"];
    cpd.fragmentFunction = [lib newFunctionWithName:@"fs_rect_clear"];
    cpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> clearPso = [dev newRenderPipelineStateWithDescriptor:cpd error:&err];
    assert(clearPso && !err);

    id<MTLComputePipelineState> cBuild = make_cpso(dev, lib, @"cs_build_indirect");
    id<MTLComputePipelineState> cAccum = make_cpso(dev, lib, @"cs_ind_accumulate");
    id<MTLComputePipelineState> cPass1 = make_cpso(dev, lib, @"cs_pass1");
    id<MTLComputePipelineState> cPass2 = make_cpso(dev, lib, @"cs_pass2");

    MTLDepthStencilDescriptor *dsd = [MTLDepthStencilDescriptor new];
    dsd.depthCompareFunction = MTLCompareFunctionLessEqual;
    dsd.depthWriteEnabled = YES;
    id<MTLDepthStencilState> dss = [dev newDepthStencilStateWithDescriptor:dsd];

    TestVert quad[6] = { {-0.3f,-0.3f, 0,0}, {0.3f,-0.3f, 1,0}, {0.3f,0.3f, 1,1}, {-0.3f,-0.3f, 0,0}, {0.3f,0.3f, 1,1}, {-0.3f,0.3f, 0,1} };
    TestDrawParams dprm[64];
    for (int i = 0; i < 64; i++) {
        float gx = ((float)(i & 7) / 7.0f) * 1.4f - 0.7f;
        float gy = ((float)(i >> 3) / 7.0f) * 1.4f - 0.7f;
        dprm[i] = (TestDrawParams){ {0.4f + (i & 7) * 0.08f, 0.3f + (i >> 3) * 0.09f, 0.75f, 1.0f}, {gx, gy, 0.45f, 0.45f} };
    }
    id<MTLBuffer> vbuf = [dev newBufferWithBytes:quad length:sizeof(quad) options:MTLResourceStorageModeShared];
    id<MTLBuffer> pbuf = [dev newBufferWithBytes:dprm length:sizeof(dprm) options:MTLResourceStorageModeShared];
    float modC[4] = {0.95f, 0.92f, 0.90f, 1.0f};
    uint32_t cfg[4] = { 1u, 1u, 8u, 4u };
    uint32_t salt[4] = { 0xCAFE0001u, 0, 0, 0 };
    float cs1[4] = {0.80f, 0.85f, 0.75f, 0.06f};
    float cs2[4] = {0.60f, 0.40f, 0.03f, 0.02f};
    float clearCol[4] = {0.1f, 0.2f, 0.9f, 1.0f};
    id<MTLBuffer> modBuf = [dev newBufferWithBytes:modC length:16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> cfgBuf = [dev newBufferWithBytes:cfg length:16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> saltBuf = [dev newBufferWithBytes:salt length:16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> cs1Buf = [dev newBufferWithBytes:cs1 length:16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> cs2Buf = [dev newBufferWithBytes:cs2 length:16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> clrBuf = [dev newBufferWithBytes:clearCol length:16 options:MTLResourceStorageModeShared];

    MTLTextureDescriptor *msCDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
    msCDesc.textureType = MTLTextureType2DMultisample; msCDesc.sampleCount = 4; msCDesc.storageMode = MTLStorageModePrivate; msCDesc.usage = MTLTextureUsageRenderTarget;
    MTLTextureDescriptor *msDDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:W height:H mipmapped:NO];
    msDDesc.textureType = MTLTextureType2DMultisample; msDDesc.sampleCount = 4; msDDesc.storageMode = MTLStorageModePrivate; msDDesc.usage = MTLTextureUsageRenderTarget;
    const MTLTextureUsage rwUsage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    id<MTLBuffer> ind3 = [dev newBufferWithLength:256 options:MTLResourceStorageModePrivate];
    id<MTLBuffer> acc3 = [dev newBufferWithLength:2048 * 4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> vis3 = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLTexture> msC3 = [dev newTextureWithDescriptor:msCDesc], msD3 = [dev newTextureWithDescriptor:msDDesc];
    id<MTLTexture> res3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, rwUsage);
    id<MTLTexture> tmpA3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, rwUsage);
    id<MTLTexture> tmpB3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, rwUsage);
    id<MTLBuffer> rb3 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    id<MTLBuffer> ind4 = [dev newBufferWithLength:256 options:MTLResourceStorageModePrivate];
    id<MTLBuffer> acc4 = [dev newBufferWithLength:2048 * 4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> vis4 = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLTexture> msC4 = [dev newTextureWithDescriptor:msCDesc], msD4 = [dev newTextureWithDescriptor:msDDesc];
    id<MTLTexture> res4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, rwUsage);
    id<MTLTexture> tmpA4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, rwUsage);
    id<MTLTexture> tmpB4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, rwUsage);
    id<MTLBuffer> rb4 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    MTLResidencySetDescriptor *rsd = [MTLResidencySetDescriptor new]; rsd.initialCapacity = 32;
    id<MTLResidencySet> rset = [dev newResidencySetWithDescriptor:rsd error:&err];
    assert(rset && !err);
    id<MTLAllocation> allocs[] = { vbuf, pbuf, modBuf, cfgBuf, saltBuf, cs1Buf, cs2Buf, clrBuf,
                                   ind4, acc4, vis4, msC4, msD4, res4, tmpA4, tmpB4, rb4 };
    for (size_t i = 0; i < sizeof(allocs) / sizeof(allocs[0]); i++) [rset addAllocation:allocs[i]];
    [rset commit]; [rset requestResidency];

    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, rset, 16, 0);
    assert(q4 != NULL);

    /* Build Metal 4 3A frame batch */
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 64 * 1024);
    {
        /* 1. GPU Culling Compute (builds indirect args) */
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(DeckMTL4CmdBeginComputePass));
        DeckMTL4CmdSetPSO *spb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*spb));
        spb->pso = DECK_MTL4_OBJ_HANDLE(cBuild); spb->tg_width = 1; spb->tg_height = 1; spb->tg_depth = 1;
        DeckMTL4CmdSetBuffer *ib0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*ib0));
        ib0->index = 0; ib0->gpu_address = ind4.gpuAddress;
        DeckMTL4CmdSetBuffer *ib1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*ib1));
        ib1->index = 1; ib1->gpu_address = cfgBuf.gpuAddress;
        DeckMTL4CmdDispatch *db = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*db));
        db->gx = 1; db->gy = 1; db->gz = 1;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

        /* 2. MSAA 4x Geometry + 8 Occlusion Queries + 64 Indirect Draws + Hardware Resolve */
        DeckMTL4CmdBeginRenderPass *rp1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp1));
        rp1->colors[0].texture = DECK_MTL4_OBJ_HANDLE(msC4); rp1->colors[0].resolve_texture = DECK_MTL4_OBJ_HANDLE(res4);
        rp1->colors[0].load_action = MTLLoadActionClear; rp1->colors[0].store_action = MTLStoreActionMultisampleResolve;
        rp1->colors[0].clear_r = 0.03; rp1->colors[0].clear_g = 0.03; rp1->colors[0].clear_b = 0.05; rp1->colors[0].clear_a = 1.0;
        rp1->depth.texture = DECK_MTL4_OBJ_HANDLE(msD4);
        rp1->depth.load_action = MTLLoadActionClear; rp1->depth.store_action = MTLStoreActionDontCare; rp1->depth.clear_depth = 1.0;
        rp1->visibility_buffer = DECK_MTL4_OBJ_HANDLE(vis4);
        rp1->wait_queue_stages = DECK_MTL4_STAGE_DISPATCH; rp1->wait_before_stages = DECK_MTL4_STAGE_VERTEX; rp1->wait_visibility = DECK_MTL4_VIS_DEVICE;

        DeckMTL4CmdSetPSO *spm = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*spm)); spm->pso = DECK_MTL4_OBJ_HANDLE(msaaPso);
        DeckMTL4CmdDSSO *ds = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_DSSO, sizeof(*ds)); ds->dsso = DECK_MTL4_OBJ_HANDLE(dss);
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp)); vp->width = W; vp->height = H; vp->zfar = 1.0;
        DeckMTL4CmdSetBuffer *vb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*vb)); vb->stage = 0; vb->index = 0; vb->gpu_address = vbuf.gpuAddress;
        DeckMTL4CmdSetBuffer *pb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*pb)); pb->stage = 0; pb->index = 1; pb->gpu_address = pbuf.gpuAddress;
        DeckMTL4CmdSetBuffer *mb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*mb)); mb->stage = 1; mb->index = 0; mb->gpu_address = modBuf.gpuAddress;

        uint64_t ind4Gpu = ind4.gpuAddress;
        for (int d = 0; d < N_IND_DRAWS; d++) {
            if ((d & 7) == 0) {
                DeckMTL4CmdVisibility *vis = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VISIBILITY, sizeof(*vis));
                vis->mode = MTLVisibilityResultModeCounting; vis->offset = (uint64_t)(d >> 3) * 8u;
            }
            DeckMTL4CmdSetBufferOffset *po = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER_OFFSET, sizeof(*po));
            po->stage = 0; po->index = 1; po->offset = (uint64_t)d * sizeof(TestDrawParams);
            DeckMTL4CmdDrawIndirect *di = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW_INDIRECT, sizeof(*di));
            di->primitive_type = MTLPrimitiveTypeTriangle; di->indirect_gpu_address = ind4Gpu;
        }
        DeckMTL4CmdVisibility *voff = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VISIBILITY, sizeof(*voff));
        voff->mode = MTLVisibilityResultModeDisabled;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        /* 3. Multi-Rect Clear Pass on resolved target */
        DeckMTL4CmdBeginRenderPass *rp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp2));
        rp2->colors[0].texture = DECK_MTL4_OBJ_HANDLE(res4); rp2->colors[0].load_action = MTLLoadActionLoad; rp2->colors[0].store_action = MTLStoreActionStore;
        rp2->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT; rp2->wait_before_stages = DECK_MTL4_STAGE_FRAGMENT; rp2->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdSetPSO *spc = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*spc)); spc->pso = DECK_MTL4_OBJ_HANDLE(clearPso);
        DeckMTL4CmdViewport *vp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp2)); vp2->width = W; vp2->height = H; vp2->zfar = 1.0;
        DeckMTL4CmdSetBuffer *cb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*cb)); cb->stage = 1; cb->index = 0; cb->gpu_address = clrBuf.gpuAddress;
        for (int r = 0; r < 4; r++) {
            DeckMTL4CmdScissor *sc = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SCISSOR, sizeof(*sc));
            sc->x = (uint64_t)r * 16; sc->y = 0; sc->width = 12; sc->height = 12;
            DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
            dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
        }
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        /* 4. ONE Coalesced Compute/Blit Encoder for all 8 post-process rounds (3x8 = 24 logical passes!) */
        DeckMTL4CmdBeginComputePass *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp));
        cp->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT; cp->wait_before_stages = DECK_MTL4_STAGE_DISPATCH; cp->wait_visibility = DECK_MTL4_VIS_DEVICE;
        for (int k = 0; k < N_POST_ROUNDS; k++) {
            /* Indirect compute dispatch */
            DeckMTL4CmdSetPSO *spa = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*spa));
            spa->pso = DECK_MTL4_OBJ_HANDLE(cAccum); spa->tg_width = 8; spa->tg_height = 8; spa->tg_depth = 1;
            DeckMTL4CmdSetBuffer *ab0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*ab0)); ab0->index = 0; ab0->gpu_address = acc4.gpuAddress;
            DeckMTL4CmdSetBuffer *ab1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*ab1)); ab1->index = 1; ab1->gpu_address = saltBuf.gpuAddress;
            DeckMTL4CmdDispatchIndirect *di = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH_INDIRECT, sizeof(*di));
            di->indirect_gpu_address = ind4Gpu; di->indirect_offset = 128;

            /* Post pass 1: res4 -> tmpA4 */
            DeckMTL4CmdSetPSO *sp1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp1));
            sp1->pso = DECK_MTL4_OBJ_HANDLE(cPass1); sp1->tg_width = 8; sp1->tg_height = 8; sp1->tg_depth = 1;
            DeckMTL4CmdSetTexture *t0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t0)); t0->index = 0; t0->resource_id = res4.gpuResourceID._impl;
            DeckMTL4CmdSetTexture *t1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t1)); t1->index = 1; t1->resource_id = tmpA4.gpuResourceID._impl;
            DeckMTL4CmdSetBuffer *b1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*b1)); b1->index = 0; b1->gpu_address = cs1Buf.gpuAddress;
            DeckMTL4CmdDispatch *d1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d1)); d1->gx = (uint32_t)(W/8); d1->gy = (uint32_t)(H/8); d1->gz = 1;

            DeckMTL4CmdBarrier *bar1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*bar1));
            bar1->kind = DECK_MTL4_BARRIER_INTRA_ENCODER; bar1->after_stages = DECK_MTL4_STAGE_DISPATCH; bar1->before_stages = DECK_MTL4_STAGE_DISPATCH; bar1->visibility = DECK_MTL4_VIS_DEVICE;

            /* Post pass 2: tmpA4 -> tmpB4 */
            DeckMTL4CmdSetPSO *sp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp2));
            sp2->pso = DECK_MTL4_OBJ_HANDLE(cPass2); sp2->tg_width = 8; sp2->tg_height = 8; sp2->tg_depth = 1;
            DeckMTL4CmdSetTexture *t2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t2)); t2->index = 0; t2->resource_id = tmpA4.gpuResourceID._impl;
            DeckMTL4CmdSetTexture *t3 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t3)); t3->index = 1; t3->resource_id = tmpB4.gpuResourceID._impl;
            DeckMTL4CmdSetBuffer *b2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BUFFER, sizeof(*b2)); b2->index = 0; b2->gpu_address = cs2Buf.gpuAddress;
            DeckMTL4CmdDispatch *d2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d2)); d2->gx = (uint32_t)(W/8); d2->gy = (uint32_t)(H/8); d2->gz = 1;

            DeckMTL4CmdBarrier *bar2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*bar2));
            bar2->kind = DECK_MTL4_BARRIER_INTRA_ENCODER; bar2->after_stages = DECK_MTL4_STAGE_DISPATCH; bar2->before_stages = DECK_MTL4_STAGE_BLIT; bar2->visibility = DECK_MTL4_VIS_DEVICE;

            /* Blit copy back: tmpB4 -> res4 */
            DeckMTL4CmdCopyT2T *tt = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_TEXTURE, sizeof(*tt));
            tt->src_texture = DECK_MTL4_OBJ_HANDLE(tmpB4); tt->dst_texture = DECK_MTL4_OBJ_HANDLE(res4);
            tt->size_w = W; tt->size_h = H; tt->size_d = 1;

            if (k + 1 < N_POST_ROUNDS) {
                DeckMTL4CmdBarrier *bar3 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_BARRIER, sizeof(*bar3));
                bar3->kind = DECK_MTL4_BARRIER_INTRA_ENCODER; bar3->after_stages = DECK_MTL4_STAGE_BLIT; bar3->before_stages = DECK_MTL4_STAGE_DISPATCH; bar3->visibility = DECK_MTL4_VIS_DEVICE;
            }
        }
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));
    }

    id<MTLFence> fence3 = [dev newFence];
    double m3_cpu[64], m3_gpu[64], m3_wall[64];
    double m4_cpu[64], m4_gpu[64], m4_wall[64];
    DeckMTL4Stats lastSt = {0};

    for (int r = -WARMUP; r < ITERS; r++) {
        for (int j = 0; j < 2; j++) {
            int run_m4 = ((r & 1) ^ j);
            if (!run_m4) {
                @autoreleasepool {
                    uint64_t t0 = deck_mtl4_now_ns();
                    id<MTLCommandBuffer> cb = [q3 commandBuffer];
                    /* 1. Build indirect */
                    id<MTLComputeCommandEncoder> ce0 = [cb computeCommandEncoder];
                    [ce0 setComputePipelineState:cBuild]; [ce0 setBuffer:ind3 offset:0 atIndex:0]; [ce0 setBuffer:cfgBuf offset:0 atIndex:1];
                    [ce0 dispatchThreadgroups:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
                    [ce0 updateFence:fence3]; [ce0 endEncoding];

                    /* 2. MSAA 4x + Occlusion + Indirect Draws + Resolve */
                    MTLRenderPassDescriptor *rp1 = [MTLRenderPassDescriptor renderPassDescriptor];
                    rp1.colorAttachments[0].texture = msC3; rp1.colorAttachments[0].resolveTexture = res3;
                    rp1.colorAttachments[0].loadAction = MTLLoadActionClear; rp1.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
                    rp1.colorAttachments[0].clearColor = MTLClearColorMake(0.03,0.03,0.05,1.0);
                    rp1.depthAttachment.texture = msD3; rp1.depthAttachment.loadAction = MTLLoadActionClear; rp1.depthAttachment.storeAction = MTLStoreActionDontCare; rp1.depthAttachment.clearDepth = 1.0;
                    rp1.visibilityResultBuffer = vis3;
                    id<MTLRenderCommandEncoder> re1 = [cb renderCommandEncoderWithDescriptor:rp1];
                    [re1 waitForFence:fence3 beforeStages:MTLRenderStageVertex];
                    [re1 setRenderPipelineState:msaaPso]; [re1 setDepthStencilState:dss];
                    [re1 setViewport:(MTLViewport){0,0,W,H,0,1}];
                    [re1 setVertexBuffer:vbuf offset:0 atIndex:0]; [re1 setVertexBuffer:pbuf offset:0 atIndex:1];
                    [re1 setFragmentBuffer:modBuf offset:0 atIndex:0];
                    for (int d = 0; d < N_IND_DRAWS; d++) {
                        if ((d & 7) == 0) [re1 setVisibilityResultMode:MTLVisibilityResultModeCounting offset:(NSUInteger)(d >> 3) * 8u];
                        [re1 setVertexBufferOffset:(NSUInteger)d * sizeof(TestDrawParams) atIndex:1];
                        [re1 drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:ind3 indirectBufferOffset:0];
                    }
                    [re1 setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0];
                    [re1 updateFence:fence3 afterStages:MTLRenderStageFragment]; [re1 endEncoding];

                    /* 3. Multi-Rect Clear */
                    MTLRenderPassDescriptor *rp2 = [MTLRenderPassDescriptor renderPassDescriptor];
                    rp2.colorAttachments[0].texture = res3; rp2.colorAttachments[0].loadAction = MTLLoadActionLoad; rp2.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> re2 = [cb renderCommandEncoderWithDescriptor:rp2];
                    [re2 waitForFence:fence3 beforeStages:MTLRenderStageFragment];
                    [re2 setRenderPipelineState:clearPso]; [re2 setViewport:(MTLViewport){0,0,W,H,0,1}];
                    [re2 setFragmentBuffer:clrBuf offset:0 atIndex:0];
                    for (int rc = 0; rc < 4; rc++) {
                        [re2 setScissorRect:(MTLScissorRect){(NSUInteger)rc * 16, 0, 12, 12}];
                        [re2 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                    }
                    [re2 updateFence:fence3 afterStages:MTLRenderStageFragment]; [re2 endEncoding];

                    /* 4. 8 Post-Process rounds (24 fenced Metal 3 encoders!) */
                    for (int k = 0; k < N_POST_ROUNDS; k++) {
                        id<MTLComputeCommandEncoder> cea = [cb computeCommandEncoder];
                        [cea waitForFence:fence3];
                        [cea setComputePipelineState:cAccum]; [cea setBuffer:acc3 offset:0 atIndex:0]; [cea setBuffer:saltBuf offset:0 atIndex:1];
                        [cea dispatchThreadgroupsWithIndirectBuffer:ind3 indirectBufferOffset:128 threadsPerThreadgroup:MTLSizeMake(8,8,1)];
                        [cea updateFence:fence3]; [cea endEncoding];

                        id<MTLComputeCommandEncoder> ce1 = [cb computeCommandEncoder];
                        [ce1 waitForFence:fence3];
                        [ce1 setComputePipelineState:cPass1]; [ce1 setTexture:res3 atIndex:0]; [ce1 setTexture:tmpA3 atIndex:1]; [ce1 setBuffer:cs1Buf offset:0 atIndex:0];
                        [ce1 dispatchThreadgroups:MTLSizeMake(W/8,H/8,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
                        [ce1 updateFence:fence3]; [ce1 endEncoding];

                        id<MTLComputeCommandEncoder> ce2 = [cb computeCommandEncoder];
                        [ce2 waitForFence:fence3];
                        [ce2 setComputePipelineState:cPass2]; [ce2 setTexture:tmpA3 atIndex:0]; [ce2 setTexture:tmpB3 atIndex:1]; [ce2 setBuffer:cs2Buf offset:0 atIndex:0];
                        [ce2 dispatchThreadgroups:MTLSizeMake(W/8,H/8,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
                        [ce2 updateFence:fence3]; [ce2 endEncoding];

                        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
                        [be waitForFence:fence3];
                        [be copyFromTexture:tmpB3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(W,H,1)
                                  toTexture:res3 destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
                        [be updateFence:fence3]; [be endEncoding];
                    }
                    [cb commit];
                    uint64_t t1 = deck_mtl4_now_ns();
                    [cb waitUntilCompleted];
                    uint64_t t2 = deck_mtl4_now_ns();
                    assert(cb.status == MTLCommandBufferStatusCompleted);
                    if (r >= 0) {
                        m3_cpu[r]  = (double)(t1 - t0) / 1e6;
                        m3_gpu[r]  = (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
                        m3_wall[r] = (double)(t2 - t0) / 1e6;
                    }
                }
            } else {
                DeckMTL4BatchReq req = {0};
                req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf; req.cmds_bytes = (uint64_t)bb.used;
                req.flags = DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE | DECK_MTL4_BATCH_FLAG_PREVALIDATED;
                deck_mtl4_queue_reset_stats(q4);
                uint64_t t0 = deck_mtl4_now_ns();
                assert(deck_mtl4_execute_batch(q4, &req) == 1);
                uint64_t t2 = deck_mtl4_now_ns();
                deck_mtl4_queue_get_stats(q4, &lastSt);
                DeckMTL4BatchReq greq = {0};
                greq.cmds_ptr = (uint64_t)(uintptr_t)bb.buf; greq.cmds_bytes = (uint64_t)bb.used;
                greq.flags = DECK_MTL4_BATCH_FLAG_MEASURE_GPU | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE | DECK_MTL4_BATCH_FLAG_PREVALIDATED;
                assert(deck_mtl4_execute_batch(q4, &greq) == 1);
                if (r >= 0) {
                    m4_cpu[r]  = (double)lastSt.total_cpu_encode_ns / 1e6;
                    m4_gpu[r]  = (greq.out_gpu_end_s - greq.out_gpu_start_s) * 1000.0;
                    m4_wall[r] = (double)(t2 - t0) / 1e6;
                }
            }
        }
    }

    /* Byte-exact verification of pixels, visibility queries, and indirect compute buffer */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:res3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(W,H,1)
                   toBuffer:rb3 destinationOffset:0 destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be copyFromTexture:res4 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(W,H,1)
                   toBuffer:rb4 destinationOffset:0 destinationBytesPerRow:W*4 destinationBytesPerImage:W*H*4];
        [be endEncoding];
        finish_mtl3(cb);
        assert(memcmp(rb3.contents, rb4.contents, W * H * 4) == 0);
        assert(memcmp(vis3.contents, vis4.contents, 64) == 0);
        assert(memcmp(acc3.contents, acc4.contents, 2048 * 4) == 0);
    }

    qsort(m3_cpu,  ITERS, sizeof(double), cmp_double);
    qsort(m3_gpu,  ITERS, sizeof(double), cmp_double);
    qsort(m3_wall, ITERS, sizeof(double), cmp_double);
    qsort(m4_cpu,  ITERS, sizeof(double), cmp_double);
    qsort(m4_gpu,  ITERS, sizeof(double), cmp_double);
    qsort(m4_wall, ITERS, sizeof(double), cmp_double);
    int mid = ITERS / 2;
    printf("  Encoders/frame: M3=35 (35 fence pairs) vs M4=%llu (2 render + 2 coalesced compute/blit, %llu indirect draws, %llu indirect disps, %llu vis, %llu resolves)\n",
           (unsigned long long)(lastSt.render_encoders + lastSt.compute_encoders),
           (unsigned long long)lastSt.indirect_draws, (unsigned long long)lastSt.indirect_dispatches,
           (unsigned long long)lastSt.visibility_queries, (unsigned long long)lastSt.msaa_resolves);
    printf("  Metal 3 (median of %d): CPU=%.3f ms | GPU=%.3f ms | Wall=%.3f ms\n",
           ITERS, m3_cpu[mid], m3_gpu[mid], m3_wall[mid]);
    printf("  Metal 4 (median of %d): CPU=%.3f ms | GPU=%.3f ms | Wall=%.3f ms\n",
           ITERS, m4_cpu[mid], m4_gpu[mid], m4_wall[mid]);
    printf("  Speedup (M3 / M4):      CPU=%.2fx  | GPU=%.2fx  | Wall=%.2fx  [pixels+vis+ind byte-exact: YES]\n",
           m3_cpu[mid] / (m4_cpu[mid] > 1e-6 ? m4_cpu[mid] : 1e-6),
           m3_gpu[mid] / (m4_gpu[mid] > 1e-6 ? m4_gpu[mid] : 1e-6),
           m3_wall[mid] / (m4_wall[mid] > 1e-6 ? m4_wall[mid] : 1e-6));

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    [rset endResidency];
}

/* ---- Test 11: Two-phase Prepare/Commit (op 61/62), Cancel, Double-Consume & 4-Thread Stress ---- */
static void test11_prepare_commit_and_concurrency(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib) {
    printf("[Test 11] Two-phase Prepare/Commit (op 61/62), cancel & 4-thread stress...\n");
    const NSUInteger W = 64, H = 64;
    MTLTextureUsage usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> rtRef = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLBuffer> rbRef = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    id<MTLRenderPipelineState> pso = make_rpso(dev, lib, @"vs_quad", @"fs_solid", MTLPixelFormatRGBA8Unorm,
                                               0, MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    TestVert qv[3] = { {-0.8f,-0.8f, 0,0}, {0.8f,-0.8f, 1,0}, {0.0f,0.8f, 0.5f,1} };
    TestDrawParams prm = { {0.8f, 0.9f, 0.7f, 1.0f}, {0.0f, 0.0f, 1.0f, 1.0f} };
    id<MTLBuffer> vb = [dev newBufferWithBytes:qv length:sizeof(qv) options:MTLResourceStorageModeShared];
    id<MTLBuffer> pb = [dev newBufferWithBytes:&prm length:sizeof(prm) options:MTLResourceStorageModeShared];
    id<MTLBuffer> cbuf = [dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
    float col[4] = {0.25f, 0.75f, 0.50f, 1.0f};
    memcpy(cbuf.contents, col, sizeof(col));

    /* Reference render on Metal 3 */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = rtRef;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1.0);
        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
        [re setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
        [re setRenderPipelineState:pso];
        [re setVertexBuffer:vb offset:0 atIndex:0];
        [re setVertexBuffer:pb offset:0 atIndex:1];
        [re setFragmentBuffer:cbuf offset:0 atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [re endEncoding];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:rtRef sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                 sourceSize:MTLSizeMake(W, H, 1) toBuffer:rbRef destinationOffset:0
     destinationBytesPerRow:W * 4 destinationBytesPerImage:W * H * 4];
        [be endEncoding];
        finish_mtl3(cb);
    }

    MTLResidencySetDescriptor *rsd = [MTLResidencySetDescriptor new];
    rsd.initialCapacity = 64;
    NSError *rerr = nil;
    id<MTLResidencySet> rset = [dev newResidencySetWithDescriptor:rsd error:&rerr];
    assert(rset != nil);
    [rset addAllocation:vb];
    [rset addAllocation:pb];
    [rset addAllocation:cbuf];
    [rset addAllocation:rtRef];

    const int NTHREADS = 4;
    const int ITERS_PER_THREAD = 16;
    NSMutableArray<id<MTLTexture>> *rts = [NSMutableArray arrayWithCapacity:NTHREADS];
    NSMutableArray<id<MTLBuffer>> *rbs = [NSMutableArray arrayWithCapacity:NTHREADS];
    for (int t = 0; t < NTHREADS; t++) {
        id<MTLTexture> tx = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
        id<MTLBuffer> rb = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
        [rts addObject:tx];
        [rbs addObject:rb];
        [rset addAllocation:tx];
        [rset addAllocation:rb];
    }
    [rset commit]; [rset requestResidency];

    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, rset, 8, 64 * 1024);
    assert(q4 != NULL);
    id<MTLSharedEvent> ev = [dev newSharedEvent];
    assert(ev != nil);

    /* (a) Single prepare -> verify not yet submitted -> commit -> double-commit returns 0 */
    {
        DeckMTL4BatchBuilder bb;
        deck_mtl4_bb_init_heap(&bb, 8192);
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rts[0]);
        rp->colors[0].load_action = MTLLoadActionClear;
        rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_r = 0.1; rp->colors[0].clear_g = 0.2; rp->colors[0].clear_b = 0.3; rp->colors[0].clear_a = 1.0;
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = W; vp->height = H; vp->zfar = 1.0;
        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(pso);
        DeckMTL4CmdSetBuffer *bv0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*bv0));
        bv0->stage = DECK_MTL4_SHADER_VERTEX; bv0->index = 0; bv0->buffer_handle = DECK_MTL4_OBJ_HANDLE(vb);
        DeckMTL4CmdSetBuffer *bv1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*bv1));
        bv1->stage = DECK_MTL4_SHADER_VERTEX; bv1->index = 1; bv1->buffer_handle = DECK_MTL4_OBJ_HANDLE(pb);
        DeckMTL4CmdSetBuffer *b0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b0));
        b0->stage = DECK_MTL4_SHADER_FRAGMENT; b0->index = 0; b0->buffer_handle = DECK_MTL4_OBJ_HANDLE(cbuf);
        DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
        dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
        DeckMTL4CmdEndPass *ep = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));
        ep->prod_after_stages = DECK_MTL4_STAGE_FRAGMENT;
        ep->prod_before_queue_stages = DECK_MTL4_STAGE_BLIT;
        ep->prod_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdBeginComputePass *cpb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cpb));
        cpb->coalesce = 1;
        cpb->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT;
        cpb->wait_before_stages = DECK_MTL4_STAGE_BLIT;
        cpb->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdCopyT2B *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*cp));
        cp->src_texture = DECK_MTL4_OBJ_HANDLE(rts[0]);
        cp->size_w = W; cp->size_h = H; cp->size_d = 1;
        cp->dst_buffer = DECK_MTL4_OBJ_HANDLE(rbs[0]);
        cp->bytes_per_row = W * 4; cp->bytes_per_image = W * H * 4;

        DeckMTL4BatchReq breq = {0};
        breq.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
        breq.cmds_bytes = (uint64_t)bb.used;
        breq.flags = DECK_MTL4_BATCH_FLAG_COALESCE_CS | DECK_MTL4_BATCH_FLAG_PREVALIDATED;
        uint32_t tok = 0;
        assert(deck_mtl4_execute_batch_impl(q4, &breq, &tok) == 1 && tok != 0);

        DeckMTL4Stats st0 = {0};
        deck_mtl4_queue_get_stats(q4, &st0);
        assert(st0.batches_submitted == 0);

        /* Cancel test first */
        DeckMTL4CommitPreparedReq creq = {0};
        creq.prepared_token = tok;
        creq.flags = DECK_MTL4_COMMIT_FLAG_CANCEL;
        assert(deck_mtl4_commit_prepared(q4, &creq) == 1);
        assert(deck_mtl4_commit_prepared(q4, &creq) == 0); /* double cancel rejected */
        DeckMTL4Stats st1 = {0};
        deck_mtl4_queue_get_stats(q4, &st1);
        assert(st1.batches_submitted == 0 && st1.allocator_resets == 1);

        /* Now prepare and commit */
        tok = 0;
        assert(deck_mtl4_execute_batch_impl(q4, &breq, &tok) == 1 && tok != 0);
        memset(&creq, 0, sizeof(creq));
        creq.prepared_token = tok;
        creq.signal_event_handle = DECK_MTL4_OBJ_HANDLE(ev);
        creq.signal_value = 1;
        assert(deck_mtl4_commit_prepared(q4, &creq) == 1);
        assert(deck_mtl4_commit_prepared(q4, &creq) == 0); /* double commit rejected */
        assert([ev waitUntilSignaledValue:1 timeoutMS:5000u] == YES);
        assert(memcmp(rbRef.contents, rbs[0].contents, W * H * 4) == 0);
        deck_mtl4_bb_destroy(&bb);
    }

    /* (b) Concurrent 4-thread prepare + commit/cancel stress (64 batches) */
    {
        __block _Atomic uint64_t next_sig = 2;
        __block _Atomic int commits_ok = 0;
        __block _Atomic int cancels_ok = 0;
        dispatch_queue_t dq = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        dispatch_apply(NTHREADS, dq, ^(size_t tid) {
            @autoreleasepool {
                DeckMTL4BatchBuilder bb;
                deck_mtl4_bb_init_heap(&bb, 8192);
                DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
                rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rts[tid]);
                rp->colors[0].load_action = MTLLoadActionClear;
                rp->colors[0].store_action = MTLStoreActionStore;
                rp->colors[0].clear_r = 0.1; rp->colors[0].clear_g = 0.2; rp->colors[0].clear_b = 0.3; rp->colors[0].clear_a = 1.0;
                DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
                vp->width = W; vp->height = H; vp->zfar = 1.0;
                DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
                sp->pso = DECK_MTL4_OBJ_HANDLE(pso);
                DeckMTL4CmdSetBuffer *bv0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*bv0));
                bv0->stage = DECK_MTL4_SHADER_VERTEX; bv0->index = 0; bv0->buffer_handle = DECK_MTL4_OBJ_HANDLE(vb);
                DeckMTL4CmdSetBuffer *bv1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*bv1));
                bv1->stage = DECK_MTL4_SHADER_VERTEX; bv1->index = 1; bv1->buffer_handle = DECK_MTL4_OBJ_HANDLE(pb);
                DeckMTL4CmdSetBuffer *b0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b0));
                b0->stage = DECK_MTL4_SHADER_FRAGMENT; b0->index = 0; b0->buffer_handle = DECK_MTL4_OBJ_HANDLE(cbuf);
                DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
                dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
                DeckMTL4CmdEndPass *ep = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));
                ep->prod_after_stages = DECK_MTL4_STAGE_FRAGMENT;
                ep->prod_before_queue_stages = DECK_MTL4_STAGE_BLIT;
                ep->prod_visibility = DECK_MTL4_VIS_DEVICE;
                DeckMTL4CmdBeginComputePass *cpb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cpb));
                cpb->coalesce = 1;
                cpb->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT;
                cpb->wait_before_stages = DECK_MTL4_STAGE_BLIT;
                cpb->wait_visibility = DECK_MTL4_VIS_DEVICE;
                DeckMTL4CmdCopyT2B *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*cp));
                cp->src_texture = DECK_MTL4_OBJ_HANDLE(rts[tid]);
                cp->size_w = W; cp->size_h = H; cp->size_d = 1;
                cp->dst_buffer = DECK_MTL4_OBJ_HANDLE(rbs[tid]);
                cp->bytes_per_row = W * 4; cp->bytes_per_image = W * H * 4;

                for (int i = 0; i < ITERS_PER_THREAD; i++) {
                    DeckMTL4BatchReq breq = {0};
                    breq.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
                    breq.cmds_bytes = (uint64_t)bb.used;
                    breq.flags = DECK_MTL4_BATCH_FLAG_COALESCE_CS | DECK_MTL4_BATCH_FLAG_PREVALIDATED;
                    uint32_t tok = 0;
                    int ok = 0;
                    for (int retry = 0; retry < 50 && !ok; retry++) {
                        ok = deck_mtl4_execute_batch_impl(q4, &breq, &tok);
                        if (!ok) usleep(100);
                    }
                    assert(ok && tok != 0);
                    DeckMTL4CommitPreparedReq creq = {0};
                    creq.prepared_token = tok;
                    if (i & 1) {
                        uint64_t sv = atomic_fetch_add(&next_sig, 1);
                        creq.signal_event_handle = DECK_MTL4_OBJ_HANDLE(ev);
                        creq.signal_value = sv;
                        assert(deck_mtl4_commit_prepared(q4, &creq) == 1);
                        atomic_fetch_add(&commits_ok, 1);
                    } else {
                        creq.flags = DECK_MTL4_COMMIT_FLAG_CANCEL;
                        assert(deck_mtl4_commit_prepared(q4, &creq) == 1);
                        atomic_fetch_add(&cancels_ok, 1);
                    }
                }
                deck_mtl4_bb_destroy(&bb);
            }
        });
        assert(deck_mtl4_queue_wait_idle(q4, 10000u) == 1);
        for (int t = 0; t < NTHREADS; t++) {
            assert(memcmp(rbRef.contents, rbs[t].contents, W * H * 4) == 0);
        }
        assert(commits_ok == NTHREADS * (ITERS_PER_THREAD / 2));
        assert(cancels_ok == NTHREADS * (ITERS_PER_THREAD / 2));
    }

    /* (c) Destroy queue with unconsumed prepared slots (must cleanly reset & release) */
    {
        DeckMTL4Queue *qTmp = deck_mtl4_queue_create(dev, rset, 4, 64 * 1024);
        assert(qTmp != NULL);
        DeckMTL4BatchBuilder bb;
        deck_mtl4_bb_init_heap(&bb, 4096);
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rts[0]);
        rp->colors[0].load_action = MTLLoadActionClear;
        rp->colors[0].store_action = MTLStoreActionStore;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));
        DeckMTL4BatchReq breq = {0};
        breq.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
        breq.cmds_bytes = (uint64_t)bb.used;
        breq.flags = DECK_MTL4_BATCH_FLAG_PREVALIDATED;
        for (int k = 0; k < 4; k++) {
            uint32_t tok = 0;
            assert(deck_mtl4_execute_batch_impl(qTmp, &breq, &tok) == 1 && tok != 0);
        }
        /* All 4 slots reserved -> 5th must fail fast (no hang!) */
        uint32_t tok5 = 0;
        assert(deck_mtl4_execute_batch_impl(qTmp, &breq, &tok5) == 0 && tok5 == 0);
        deck_mtl4_bb_destroy(&bb);
        deck_mtl4_queue_destroy(qTmp);
    }

    deck_mtl4_queue_destroy(q4);
    [rset endResidency];
    printf("  PASS (prepare/commit byte-exact, cancel+double-consume rejected, 4-thread x 16 stress, leak-free destroy)\n");
}

/* ---- Test 12: Handle Cache (Zero ObjC in hot loop) + op 60 MTL4FX Probe ---- */
static void test12_handle_cache_and_fx_probe(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib) {
    printf("[Test 12] Generation-stamped handle cache & op 60 MTL4FX probe...\n");
    DeckMTL4FXQueryReq fx = {0};
    fx.device_handle = DECK_MTL4_OBJ_HANDLE(dev);
    fx.action = 0;
    assert(deck_mtl4_query_fx_caps(dev, &fx) == 1);
    assert(fx.out_available == 1);

    const NSUInteger W = 64, H = 64;
    MTLTextureUsage usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> rt3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> rt4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, usage);
    id<MTLTexture> tex = make_tex2d(dev, 4, 4, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModeShared, MTLTextureUsageShaderRead);
    uint8_t px[64];
    for (int i = 0; i < 16; i++) {
        px[i*4+0] = (uint8_t)(i * 16);
        px[i*4+1] = (uint8_t)(255 - i * 12);
        px[i*4+2] = (uint8_t)((i * 37) & 255);
        px[i*4+3] = 255;
    }
    [tex replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:px bytesPerRow:16];
    id<MTLSamplerState> smp = make_sampler(dev, MTLSamplerMinMagFilterLinear);
    TestVert qv[3] = { {-0.8f,-0.8f, 0,0}, {0.8f,-0.8f, 1,0}, {0.0f,0.8f, 0.5f,1} };
    uint16_t idxData[3] = {0, 1, 2};
    id<MTLBuffer> vb = [dev newBufferWithBytes:qv length:sizeof(qv) options:MTLResourceStorageModeShared];
    id<MTLBuffer> ib = [dev newBufferWithBytes:idxData length:sizeof(idxData) options:MTLResourceStorageModeShared];
    TestDrawParams prm = { {1, 1, 1, 1}, {0, 0, 1, 1} };
    id<MTLBuffer> pb = [dev newBufferWithBytes:&prm length:sizeof(prm) options:MTLResourceStorageModeShared];
    float mod[4] = {1, 1, 1, 1};
    id<MTLBuffer> mb = [dev newBufferWithBytes:mod length:sizeof(mod) options:MTLResourceStorageModeShared];
    id<MTLRenderPipelineState> pso = make_rpso(dev, lib, @"vs_quad", @"fs_sampled", MTLPixelFormatRGBA8Unorm,
                                               0, MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    id<MTLBuffer> rb3 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> rb4 = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = rt3;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
        [re setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
        [re setRenderPipelineState:pso];
        [re setVertexBuffer:vb offset:0 atIndex:0];
        [re setVertexBuffer:pb offset:0 atIndex:1];
        [re setFragmentBuffer:mb offset:0 atIndex:0];
        [re setFragmentTexture:tex atIndex:0];
        [re setFragmentSamplerState:smp atIndex:0];
        [re setTriangleFillMode:MTLTriangleFillModeFill];
        [re setCullMode:MTLCullModeNone];
        [re setDepthClipMode:MTLDepthClipModeClip];
        [re setDepthBias:0.0f slopeScale:0.0f clamp:0.0f];
        [re setFrontFacingWinding:MTLWindingClockwise];
        [re setBlendColorRed:0.5f green:0.5f blue:0.5f alpha:1.0f];
        [re drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:3 indexType:MTLIndexTypeUInt16 indexBuffer:ib indexBufferOffset:0];
        [re endEncoding];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:rt3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                 sourceSize:MTLSizeMake(W, H, 1) toBuffer:rb3 destinationOffset:0
     destinationBytesPerRow:W * 4 destinationBytesPerImage:W * H * 4];
        [be endEncoding];
        finish_mtl3(cb);
    }

    MTLResidencySetDescriptor *rsd12 = [MTLResidencySetDescriptor new];
    rsd12.initialCapacity = 32;
    NSError *rerr12 = nil;
    id<MTLResidencySet> rset = [dev newResidencySetWithDescriptor:rsd12 error:&rerr12];
    assert(rset != nil);
    [rset addAllocation:rt4]; [rset addAllocation:tex];
    [rset addAllocation:vb]; [rset addAllocation:ib];
    [rset addAllocation:pb]; [rset addAllocation:mb]; [rset addAllocation:rb4];
    [rset commit]; [rset requestResidency];

    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, rset, 4, 64 * 1024);
    assert(q4 != NULL);
    DeckMTL4BatchBuilder bb;
    deck_mtl4_bb_init_heap(&bb, 64 * 1024);
    DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
    rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(rt4);
    rp->colors[0].load_action = MTLLoadActionClear;
    rp->colors[0].store_action = MTLStoreActionStore;
    rp->colors[0].clear_a = 1.0;
    DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
    vp->width = W; vp->height = H; vp->zfar = 1.0;
    DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
    sp->pso = DECK_MTL4_OBJ_HANDLE(pso);
    DeckMTL4CmdRasterizer *ra = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_RASTERIZER, sizeof(*ra));
    ra->fill_mode = MTLTriangleFillModeFill; ra->cull_mode = MTLCullModeNone;
    ra->depth_clip_mode = MTLDepthClipModeClip; ra->winding = MTLWindingClockwise;
    DeckMTL4CmdBlendColor *bc = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BLEND_COLOR, sizeof(*bc));
    bc->r = 0.5f; bc->g = 0.5f; bc->b = 0.5f; bc->a = 1.0f;
    /* Bind by handle ONLY (gpu_address=0, resource_id=0) repeatedly to exercise hcache hit path */
    for (int r = 0; r < 64; r++) {
        DeckMTL4CmdSetBuffer *b0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b0));
        b0->stage = DECK_MTL4_SHADER_VERTEX; b0->index = 0; b0->buffer_handle = DECK_MTL4_OBJ_HANDLE(vb);
        DeckMTL4CmdSetBuffer *b1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b1));
        b1->stage = DECK_MTL4_SHADER_VERTEX; b1->index = 1; b1->buffer_handle = DECK_MTL4_OBJ_HANDLE(pb);
        DeckMTL4CmdSetBuffer *b2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b2));
        b2->stage = DECK_MTL4_SHADER_FRAGMENT; b2->index = 0; b2->buffer_handle = DECK_MTL4_OBJ_HANDLE(mb);
        DeckMTL4CmdSetTexture *tx = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_TEXTURE, sizeof(*tx));
        tx->stage = DECK_MTL4_SHADER_FRAGMENT; tx->index = 0; tx->texture_handle = DECK_MTL4_OBJ_HANDLE(tex);
        DeckMTL4CmdSetSampler *sm = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_SET_SAMPLER, sizeof(*sm));
        sm->stage = DECK_MTL4_SHADER_FRAGMENT; sm->index = 0; sm->sampler_handle = DECK_MTL4_OBJ_HANDLE(smp);
        DeckMTL4CmdDrawIndexed *di = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_RENDER_DRAW_INDEXED, sizeof(*di));
        di->primitive_type = MTLPrimitiveTypeTriangle;
        di->index_count = 3; di->index_type = MTLIndexTypeUInt16;
        di->index_buffer_handle = DECK_MTL4_OBJ_HANDLE(ib); di->instance_count = 1;
    }
    DeckMTL4CmdEndPass *ep = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_RENDER_PASS, sizeof(*ep));
    ep->prod_after_stages = DECK_MTL4_STAGE_FRAGMENT;
    /* prod_before_queue_stages left 0 to exercise deck_mtl4_infer_next_queue_stages -> BLIT */
    DeckMTL4CmdBeginComputePass *cpb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cpb));
    cpb->coalesce = 1;
    cpb->wait_queue_stages = DECK_MTL4_STAGE_FRAGMENT;
    cpb->wait_before_stages = DECK_MTL4_STAGE_BLIT;
    cpb->wait_visibility = DECK_MTL4_VIS_DEVICE;
    DeckMTL4CmdCopyT2B *cp = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*cp));
    cp->src_texture = DECK_MTL4_OBJ_HANDLE(rt4);
    cp->size_w = W; cp->size_h = H; cp->size_d = 1;
    cp->dst_buffer = DECK_MTL4_OBJ_HANDLE(rb4);
    cp->bytes_per_row = W * 4; cp->bytes_per_image = W * H * 4;

    DeckMTL4BatchReq req = {0};
    req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
    req.cmds_bytes = (uint64_t)bb.used;
    req.flags = DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &req) == 1);
    if (memcmp(rb3.contents, rb4.contents, W * H * 4) != 0) {
        const uint32_t *a3 = rb3.contents, *a4 = rb4.contents;
        for (NSUInteger i = 0; i < W * H; i++) {
            if (a3[i] != a4[i]) {
                fprintf(stderr, "DIFF at %lu (%lu,%lu): m3=0x%08x m4=0x%08x\n",
                        (unsigned long)i, (unsigned long)(i % W), (unsigned long)(i / W), a3[i], a4[i]);
                break;
            }
        }
        abort();
    }

    deck_mtl4_bb_destroy(&bb);
    deck_mtl4_queue_destroy(q4);
    [rset endResidency];
    printf("  PASS (handle-only drawIndexed + cached rast/blend IMPs byte-exact, op60 FX avail=%u temp=%u spat=%u comp=%u)\n",
           fx.out_available, fx.out_temporal, fx.out_spatial, fx.out_compiler);
}

/* ---- Test 13: Native MTL4FXTemporalScaler Zero-Split Inline vs M4->M3->M4 Split ---- */
typedef struct Test13SplitCtx {
    id<MTLCommandQueue> q3;
    id<MTLFXTemporalScaler> scaler3;
    id<MTLTexture> color, depth, motion, output;
    uint32_t iw, ih;
    int reset;
} Test13SplitCtx;

static int test13_split_callback(void *user_ctx, void *sync_event_obj, uint64_t wait_val, uint64_t sig_val) {
    Test13SplitCtx *ctx = (Test13SplitCtx *)user_ctx;
    id<MTLSharedEvent> ev = (__bridge id<MTLSharedEvent>)sync_event_obj;
    @autoreleasepool {
        id<MTLCommandBuffer> cb = [ctx->q3 commandBuffer];
        [cb encodeWaitForEvent:ev value:wait_val];
        ctx->scaler3.colorTexture = ctx->color;
        ctx->scaler3.depthTexture = ctx->depth;
        ctx->scaler3.motionTexture = ctx->motion;
        ctx->scaler3.outputTexture = ctx->output;
        ctx->scaler3.inputContentWidth = ctx->iw;
        ctx->scaler3.inputContentHeight = ctx->ih;
        ctx->scaler3.jitterOffsetX = 0.0f;
        ctx->scaler3.jitterOffsetY = 0.0f;
        ctx->scaler3.motionVectorScaleX = 1.0f;
        ctx->scaler3.motionVectorScaleY = 1.0f;
        ctx->scaler3.preExposure = 1.0f;
        ctx->scaler3.reset = ctx->reset ? YES : NO;
        ctx->scaler3.depthReversed = NO;
        [ctx->scaler3 encodeToCommandBuffer:cb];
        [cb encodeSignalEvent:ev value:sig_val];
        [cb commit];
    }
    return 1;
}

static void test13_mtl4fx_temporal_inline(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib, int validationMode) {
    printf("[Test 13] Native MTL4FXTemporalScaler zero-split inline (kind=4, 120B ABI)...\n");
    _Static_assert(sizeof(DeckMTL4FXTemporalSeg) == 120u, "DeckMTL4FXTemporalSeg must be 120 bytes");
    _Static_assert(DECK_MTL4_SEG_FX_TEMPORAL == 4u, "DECK_MTL4_SEG_FX_TEMPORAL must be 4");

    DeckMTL4FXQueryReq fx = {0};
    fx.device_handle = DECK_MTL4_OBJ_HANDLE(dev);
    assert(deck_mtl4_query_fx_caps(dev, &fx) == 1);
    if (!fx.out_temporal) {
        printf("  SKIP (MTL4FXTemporalScaler not supported on this device)\n");
        return;
    }

    const NSUInteger IW = 640, IH = 360;
    const NSUInteger OW = 1280, OH = 720;
    const MTLPixelFormat cFmt = MTLPixelFormatRGBA16Float;
    const MTLPixelFormat dFmt = MTLPixelFormatDepth32Float;
    const MTLPixelFormat mFmt = MTLPixelFormatRG16Float;
    const MTLPixelFormat oFmt = MTLPixelFormatRGBA16Float;

    MTLFXTemporalScalerDescriptor *sd = [MTLFXTemporalScalerDescriptor new];
    sd.colorTextureFormat = cFmt;
    sd.depthTextureFormat = dFmt;
    sd.motionTextureFormat = mFmt;
    sd.outputTextureFormat = oFmt;
    sd.inputWidth = IW; sd.inputHeight = IH;
    sd.outputWidth = OW; sd.outputHeight = OH;
    sd.autoExposureEnabled = YES;
    sd.requiresSynchronousInitialization = YES;
    id<MTLFXTemporalScaler> scaler3 = [sd newTemporalScalerWithDevice:dev];
    assert(scaler3 != nil);

    MTLTextureUsage cUse = scaler3.colorTextureUsage | MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    MTLTextureUsage dUse = scaler3.depthTextureUsage | MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    MTLTextureUsage mUse = scaler3.motionTextureUsage | MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    MTLTextureUsage oUse = scaler3.outputTextureUsage | MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;

    id<MTLTexture> colorA  = make_tex2d(dev, IW, IH, cFmt, 1, MTLStorageModePrivate, cUse);
    id<MTLTexture> depthA  = make_tex2d(dev, IW, IH, dFmt, 1, MTLStorageModePrivate, dUse);
    id<MTLTexture> motionA = make_tex2d(dev, IW, IH, mFmt, 1, MTLStorageModePrivate, mUse);
    id<MTLTexture> outA    = make_tex2d(dev, OW, OH, oFmt, 1, MTLStorageModePrivate, oUse);
    id<MTLTexture> colorB  = make_tex2d(dev, IW, IH, cFmt, 1, MTLStorageModePrivate, cUse);
    id<MTLTexture> depthB  = make_tex2d(dev, IW, IH, dFmt, 1, MTLStorageModePrivate, dUse);
    id<MTLTexture> motionB = make_tex2d(dev, IW, IH, mFmt, 1, MTLStorageModePrivate, mUse);
    id<MTLTexture> outB    = make_tex2d(dev, OW, OH, oFmt, 1, MTLStorageModePrivate, oUse);

    const NSUInteger rowBytes = OW * 8u; /* RGBA16Float */
    const NSUInteger imgBytes = rowBytes * OH;
    id<MTLBuffer> rbA = [dev newBufferWithLength:imgBytes options:MTLResourceStorageModeShared];
    id<MTLBuffer> rbB = [dev newBufferWithLength:imgBytes options:MTLResourceStorageModeShared];

    id<MTLRenderPipelineState> rpso = make_rpso(dev, lib, @"vs_quad", @"fs_solid", cFmt,
                                                NO, MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    TestVert qv[3] = { {-0.9f, -0.9f, 0, 0}, {0.9f, -0.9f, 1, 0}, {0.0f, 0.9f, 0.5f, 1} };
    TestDrawParams prm = { {1, 1, 1, 1}, {0, 0, 1, 1} };
    float colVal[4] = {0.8f, 0.45f, 0.25f, 1.0f};
    id<MTLBuffer> vb = [dev newBufferWithBytes:qv length:sizeof(qv) options:MTLResourceStorageModeShared];
    id<MTLBuffer> pb = [dev newBufferWithBytes:&prm length:sizeof(prm) options:MTLResourceStorageModeShared];
    id<MTLBuffer> cb = [dev newBufferWithBytes:colVal length:sizeof(colVal) options:MTLResourceStorageModeShared];

    MTLResidencySetDescriptor *rsd = [MTLResidencySetDescriptor new];
    rsd.initialCapacity = 32;
    NSError *rerr = nil;
    id<MTLResidencySet> rset = [dev newResidencySetWithDescriptor:rsd error:&rerr];
    assert(rset && !rerr);
    id<MTLAllocation> allocs[] = { colorA, depthA, motionA, outA, colorB, depthB, motionB, outB, rbA, rbB, vb, pb, cb };
    for (size_t i = 0; i < sizeof(allocs) / sizeof(allocs[0]); i++) [rset addAllocation:allocs[i]];
    [rset commit]; [rset requestResidency];

    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, rset, 8, 64 * 1024);
    assert(q4 != NULL);

    /* Clear motion & depth inputs cleanly once */
    {
        id<MTLCommandBuffer> ccb = [q3 commandBuffer];
        for (int k = 0; k < 2; k++) {
            MTLRenderPassDescriptor *drp = [MTLRenderPassDescriptor renderPassDescriptor];
            drp.depthAttachment.texture = k ? depthB : depthA;
            drp.depthAttachment.loadAction = MTLLoadActionClear;
            drp.depthAttachment.storeAction = MTLStoreActionStore;
            drp.depthAttachment.clearDepth = 0.5;
            [[ccb renderCommandEncoderWithDescriptor:drp] endEncoding];

            MTLRenderPassDescriptor *mrp = [MTLRenderPassDescriptor renderPassDescriptor];
            mrp.colorAttachments[0].texture = k ? motionB : motionA;
            mrp.colorAttachments[0].loadAction = MTLLoadActionClear;
            mrp.colorAttachments[0].storeAction = MTLStoreActionStore;
            mrp.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);
            [[ccb renderCommandEncoderWithDescriptor:mrp] endEncoding];
        }
        finish_mtl3(ccb);
    }

    /* Warm up Path B inline scaler cache so steady-state timing excludes shader compile */
    auto DeckMTL4BatchBuilder bbA, bbB;
    deck_mtl4_bb_init_heap(&bbA, 16 * 1024);
    deck_mtl4_bb_init_heap(&bbB, 16 * 1024);

    Test13SplitCtx splitCtx = { q3, scaler3, colorA, depthA, motionA, outA, (uint32_t)IW, (uint32_t)IH, 1 };

    /* Build Path A (M4 Render -> SYNC_CALLBACK M3 MetalFX -> M4 T2B copy) */
    {
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(colorA);
        rp->colors[0].load_action = MTLLoadActionClear; rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_r = 0.08; rp->colors[0].clear_g = 0.12; rp->colors[0].clear_b = 0.20; rp->colors[0].clear_a = 1.0;
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = IW; vp->height = IH; vp->zfar = 1.0;
        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(rpso);
        DeckMTL4CmdSetBuffer *b0 = deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b0));
        b0->stage = DECK_MTL4_SHADER_VERTEX; b0->index = 0; b0->gpu_address = vb.gpuAddress;
        DeckMTL4CmdSetBuffer *b1 = deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b1));
        b1->stage = DECK_MTL4_SHADER_VERTEX; b1->index = 1; b1->gpu_address = pb.gpuAddress;
        DeckMTL4CmdSetBuffer *bf = deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*bf));
        bf->stage = DECK_MTL4_SHADER_FRAGMENT; bf->index = 0; bf->gpu_address = cb.gpuAddress;
        DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
        dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
        deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4CmdSyncCallback *sc = deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_SYNC_CALLBACK, sizeof(*sc));
        sc->fn_ptr = (uint64_t)(uintptr_t)test13_split_callback;
        sc->ctx_ptr = (uint64_t)(uintptr_t)&splitCtx;

        DeckMTL4CmdCopyT2B *cp = deck_mtl4_bb_append(&bbA, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*cp));
        cp->src_texture = DECK_MTL4_OBJ_HANDLE(outA);
        cp->size_w = OW; cp->size_h = OH; cp->size_d = 1;
        cp->dst_buffer = DECK_MTL4_OBJ_HANDLE(rbA);
        cp->bytes_per_row = (uint32_t)rowBytes; cp->bytes_per_image = (uint32_t)imgBytes;
    }

    /* Build Path B (Single MTL4CommandBuffer: Render -> inline FX_TEMPORAL -> T2B copy) */
    {
        DeckMTL4CmdBeginRenderPass *rp = deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_BEGIN_RENDER_PASS, sizeof(*rp));
        rp->colors[0].texture = DECK_MTL4_OBJ_HANDLE(colorB);
        rp->colors[0].load_action = MTLLoadActionClear; rp->colors[0].store_action = MTLStoreActionStore;
        rp->colors[0].clear_r = 0.08; rp->colors[0].clear_g = 0.12; rp->colors[0].clear_b = 0.20; rp->colors[0].clear_a = 1.0;
        DeckMTL4CmdViewport *vp = deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_RENDER_SET_VIEWPORT, sizeof(*vp));
        vp->width = IW; vp->height = IH; vp->zfar = 1.0;
        DeckMTL4CmdSetPSO *sp = deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_RENDER_SET_PSO, sizeof(*sp));
        sp->pso = DECK_MTL4_OBJ_HANDLE(rpso);
        DeckMTL4CmdSetBuffer *b0 = deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b0));
        b0->stage = DECK_MTL4_SHADER_VERTEX; b0->index = 0; b0->gpu_address = vb.gpuAddress;
        DeckMTL4CmdSetBuffer *b1 = deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*b1));
        b1->stage = DECK_MTL4_SHADER_VERTEX; b1->index = 1; b1->gpu_address = pb.gpuAddress;
        DeckMTL4CmdSetBuffer *bf = deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_RENDER_SET_BUFFER, sizeof(*bf));
        bf->stage = DECK_MTL4_SHADER_FRAGMENT; bf->index = 0; bf->gpu_address = cb.gpuAddress;
        DeckMTL4CmdDraw *dr = deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_RENDER_DRAW, sizeof(*dr));
        dr->primitive_type = MTLPrimitiveTypeTriangle; dr->vertex_count = 3; dr->instance_count = 1;
        deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_END_RENDER_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4CmdFXTemporal *fxCmd = deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_FX_TEMPORAL, sizeof(*fxCmd));
        fxCmd->seg.color_tex = DECK_MTL4_OBJ_HANDLE(colorB);
        fxCmd->seg.depth_tex = DECK_MTL4_OBJ_HANDLE(depthB);
        fxCmd->seg.motion_tex = DECK_MTL4_OBJ_HANDLE(motionB);
        fxCmd->seg.output_tex = DECK_MTL4_OBJ_HANDLE(outB);
        fxCmd->seg.color_format = (uint32_t)cFmt;
        fxCmd->seg.depth_format = (uint32_t)dFmt;
        fxCmd->seg.motion_format = (uint32_t)mFmt;
        fxCmd->seg.output_format = (uint32_t)oFmt;
        fxCmd->seg.input_width = (uint32_t)IW;
        fxCmd->seg.input_height = (uint32_t)IH;
        fxCmd->seg.output_width = (uint32_t)OW;
        fxCmd->seg.output_height = (uint32_t)OH;
        fxCmd->seg.input_content_width = (uint32_t)IW;
        fxCmd->seg.input_content_height = (uint32_t)IH;
        fxCmd->seg.flags = DECK_MTL4_FX_FLAG_RESET | DECK_MTL4_FX_FLAG_AUTO_EXPOSURE;
        fxCmd->seg.motion_scale_x = 1.0f;
        fxCmd->seg.motion_scale_y = 1.0f;
        fxCmd->seg.pre_exposure = 1.0f;

        DeckMTL4CmdCopyT2B *cp = deck_mtl4_bb_append(&bbB, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*cp));
        cp->src_texture = DECK_MTL4_OBJ_HANDLE(outB);
        cp->size_w = OW; cp->size_h = OH; cp->size_d = 1;
        cp->dst_buffer = DECK_MTL4_OBJ_HANDLE(rbB);
        cp->bytes_per_row = (uint32_t)rowBytes; cp->bytes_per_image = (uint32_t)imgBytes;
    }

    /* Run both paths once for correctness + warmup */
    DeckMTL4BatchReq reqA = {0};
    reqA.cmds_ptr = (uint64_t)(uintptr_t)bbA.buf; reqA.cmds_bytes = bbA.used;
    reqA.flags = DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &reqA) == 1);

    DeckMTL4BatchReq reqB = {0};
    reqB.cmds_ptr = (uint64_t)(uintptr_t)bbB.buf; reqB.cmds_bytes = bbB.used;
    reqB.flags = DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
    assert(deck_mtl4_execute_batch(q4, &reqB) == 1);

    /* Validate output pixels: finite, non-zero, and closely matches M3 MetalFX */
    const uint16_t *pA = (const uint16_t *)rbA.contents;
    const uint16_t *pB = (const uint16_t *)rbB.contents;
    const NSUInteger nPix = OW * OH;
    NSUInteger nonZeroB = 0;
    double maxAbsDiff = 0.0, sumAbsDiff = 0.0;
    for (NSUInteger i = 0; i < nPix * 4u; i++) {
        _Float16 a = 0, b = 0;
        memcpy(&a, &pA[i], 2);
        memcpy(&b, &pB[i], 2);
        float fa = (float)a, fb = (float)b;
        assert(isfinite(fa) && isfinite(fb));
        if (fabsf(fb) > 1e-3f) nonZeroB++;
        double d = fabs((double)fa - (double)fb);
        if (d > maxAbsDiff) maxAbsDiff = d;
        sumAbsDiff += d;
    }
    double mae = sumAbsDiff / (double)(nPix * 4u);
    assert(nonZeroB > nPix);
    assert(mae < 0.02);

    /* Test invalid FX_TEMPORAL returns clean fallback without crash */
    {
        DeckMTL4BatchBuilder bbBad;
        deck_mtl4_bb_init_heap(&bbBad, 512);
        DeckMTL4CmdFXTemporal *bad = deck_mtl4_bb_append(&bbBad, DECK_MTL4_OP_FX_TEMPORAL, sizeof(*bad));
        bad->seg.color_tex = DECK_MTL4_OBJ_HANDLE(colorB); /* missing depth/motion/output */
        DeckMTL4BatchReq rBad = {0};
        rBad.cmds_ptr = (uint64_t)(uintptr_t)bbBad.buf; rBad.cmds_bytes = bbBad.used;
        rBad.flags = DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        assert(deck_mtl4_execute_batch(q4, &rBad) == 0);
        assert(rBad.out_fallback_reason == DECK_MTL4_FB_INVALID_ARGS);
        deck_mtl4_bb_destroy(&bbBad);
    }

    /* Timed comparison: M4->M3->M4 split vs single-CB inline MTL4FXTemporalScaler */
    const int WARMUP = validationMode ? 1 : 4;
    const int ITERS  = validationMode ? 3 : 15;
    double split_cpu[32], split_wall[32], inline_cpu[32], inline_wall[32];
    splitCtx.reset = 0;
    DeckMTL4CmdFXTemporal *fxCmdPtr = (DeckMTL4CmdFXTemporal *)(bbB.buf + bbB.used - sizeof(DeckMTL4CmdCopyT2B) - sizeof(DeckMTL4CmdFXTemporal));
    fxCmdPtr->seg.flags = DECK_MTL4_FX_FLAG_AUTO_EXPOSURE; /* steady-state temporal reuse */

    for (int r = -WARMUP; r < ITERS; r++) {
        for (int j = 0; j < 2; j++) {
            int run_inline = ((r & 1) ^ j);
            deck_mtl4_queue_reset_stats(q4);
            DeckMTL4BatchReq req = {0};
            req.cmds_ptr = (uint64_t)(uintptr_t)(run_inline ? bbB.buf : bbA.buf);
            req.cmds_bytes = (uint64_t)(run_inline ? bbB.used : bbA.used);
            req.flags = DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
            uint64_t t0 = deck_mtl4_now_ns();
            assert(deck_mtl4_execute_batch(q4, &req) == 1);
            uint64_t t2 = deck_mtl4_now_ns();
            DeckMTL4Stats st = {0};
            deck_mtl4_queue_get_stats(q4, &st);
            if (r >= 0) {
                if (run_inline) {
                    inline_cpu[r] = (double)st.total_cpu_encode_ns / 1e6;
                    inline_wall[r] = (double)(t2 - t0) / 1e6;
                } else {
                    split_cpu[r] = (double)st.total_cpu_encode_ns / 1e6;
                    split_wall[r] = (double)(t2 - t0) / 1e6;
                }
            }
        }
    }
    qsort(split_cpu, ITERS, sizeof(double), cmp_double);
    qsort(split_wall, ITERS, sizeof(double), cmp_double);
    qsort(inline_cpu, ITERS, sizeof(double), cmp_double);
    qsort(inline_wall, ITERS, sizeof(double), cmp_double);
    int mid = ITERS / 2;

    deck_mtl4_bb_destroy(&bbA);
    deck_mtl4_bb_destroy(&bbB);
    deck_mtl4_queue_destroy(q4);
    [rset endResidency];

    printf("  PASS (640x360->1280x720 RGBA16F, MAE=%.5f, maxDiff=%.5f, clean fallback OK)\n", mae, maxAbsDiff);
    printf("    Split M4->M3->M4 (median of %d): CPU=%.3f ms | Wall=%.3f ms\n", ITERS, split_cpu[mid], split_wall[mid]);
    printf("    Inline MTL4FX    (median of %d): CPU=%.3f ms | Wall=%.3f ms\n", ITERS, inline_cpu[mid], inline_wall[mid]);
    printf("    Speedup (Split / Inline):        CPU=%.2fx  | Wall=%.2fx\n",
           split_cpu[mid] / (inline_cpu[mid] > 1e-6 ? inline_cpu[mid] : 1e-6),
           split_wall[mid] / (inline_wall[mid] > 1e-6 ? inline_wall[mid] : 1e-6));
}

/* =========================================================================
 * TEST 14: Wave 13 stabilization — default opt-in OFF, coalesced compute
 *          barrier, inter-batch queue barrier, async MTL4CommitFeedback
 *          timing + lookup_serial, and fault circuit-breaker.
 * ========================================================================= */
static void test14_wave13_stabilization(id<MTLDevice> dev, id<MTLCommandQueue> q3, id<MTLLibrary> lib) {
    printf("[Test 14] Wave 13 stabilization (opt-in, barriers, async feedback, circuit-breaker)...\n");

    /* 1. Default opt-in OFF check with MADEIRA_MTL4 unset and override -1. */
    unsetenv("MADEIRA_MTL4");
    deck_mtl4_set_override_mode(-1);
    assert(deck_mtl4_effective_mode(-1) == DECK_MTL4_MODE_OFF);
    assert(deck_mtl4_should_enable(dev, -1) == 0);
    deck_mtl4_set_override_mode(DECK_MTL4_MODE_OFF);
    {
        DeckMTL4Queue *qoff = deck_mtl4_queue_create(dev, nil, 8, 0);
        assert(qoff != NULL);
        uint8_t dummy[8] = {0};
        DeckMTL4CmdHeader *dh = (DeckMTL4CmdHeader *)dummy;
        dh->op = DECK_MTL4_OP_NOP; dh->size = 8;
        DeckMTL4BatchReq r = {0};
        r.cmds_ptr = (uint64_t)(uintptr_t)dummy;
        r.cmds_bytes = 8;
        assert(deck_mtl4_execute_batch(qoff, &r) == 0);
        assert(r.out_fallback_reason == DECK_MTL4_FB_DISABLED);
        deck_mtl4_queue_destroy(qoff);
    }
    deck_mtl4_set_override_mode(DECK_MTL4_MODE_AUTO);

    const NSUInteger W = 64, H = 64;
    const size_t NBYTES = W * H * 4;
    id<MTLComputePipelineState> cpso1 = make_cpso(dev, lib, @"cs_pass1");
    id<MTLComputePipelineState> cpso2 = make_cpso(dev, lib, @"cs_pass2");
    MTLTextureUsage tUse = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    id<MTLTexture> srcTex = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModeShared, MTLTextureUsageShaderRead);
    uint8_t *px = (uint8_t *)malloc(NBYTES);
    assert(px != NULL);
    for (NSUInteger y = 0; y < H; y++) {
        for (NSUInteger x = 0; x < W; x++) {
            size_t i = (y * W + x) * 4;
            px[i + 0] = (uint8_t)((x * 3 + y) & 255);
            px[i + 1] = (uint8_t)(((x * 5) ^ (y * 7)) & 255);
            px[i + 2] = (uint8_t)(((x + y * 2) * 3) & 255);
            px[i + 3] = 255;
        }
    }
    [srcTex replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:px bytesPerRow:W * 4];
    free(px);

    float csPrm1[4] = {0.8f, 0.9f, 0.7f, 0.08f};
    float csPrm2[4] = {0.6f, 0.4f, 0.03f, 0.04f};

    /* Reference Metal 3 output */
    id<MTLTexture> mid3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, tUse);
    id<MTLTexture> out3 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, tUse);
    id<MTLBuffer> rb3 = [dev newBufferWithLength:NBYTES options:MTLResourceStorageModeShared];
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
        [ce setComputePipelineState:cpso1];
        [ce setTexture:srcTex atIndex:0];
        [ce setTexture:mid3 atIndex:1];
        [ce setBytes:csPrm1 length:sizeof(csPrm1) atIndex:0];
        [ce dispatchThreadgroups:MTLSizeMake(W / 8, H / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [ce setComputePipelineState:cpso2];
        [ce setTexture:mid3 atIndex:0];
        [ce setTexture:out3 atIndex:1];
        [ce setBytes:csPrm2 length:sizeof(csPrm2) atIndex:0];
        [ce dispatchThreadgroups:MTLSizeMake(W / 8, H / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [ce endEncoding];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromTexture:out3 sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                 sourceSize:MTLSizeMake(W, H, 1) toBuffer:rb3 destinationOffset:0
     destinationBytesPerRow:W * 4 destinationBytesPerImage:NBYTES];
        [be endEncoding];
        finish_mtl3(cb);
    }

    /* 2. Coalesced compute barrier GPU correctness (1 encoder, explicit intra-encoder barrier) */
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 8, 0);
    assert(q4 != NULL);
    id<MTLTexture> mid4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, tUse);
    id<MTLTexture> out4 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, tUse);
    id<MTLBuffer> rb4 = [dev newBufferWithLength:NBYTES options:MTLResourceStorageModeShared];
    id<MTLSharedEvent> ev = [dev newSharedEvent];
    assert(ev != nil);

    {
        DeckMTL4BatchBuilder bb;
        deck_mtl4_bb_init_heap(&bb, 8192);
        DeckMTL4CmdBeginComputePass *cp1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp1));
        cp1->coalesce = 1;
        cp1->wait_queue_stages = DECK_MTL4_STAGE_ALL;
        cp1->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
        cp1->wait_visibility = DECK_MTL4_VIS_DEVICE;

        DeckMTL4CmdSetPSO *sp1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp1));
        sp1->pso = DECK_MTL4_OBJ_HANDLE(cpso1); sp1->tg_width = 8; sp1->tg_height = 8; sp1->tg_depth = 1;
        DeckMTL4CmdSetTexture *t0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t0));
        t0->index = 0; t0->texture_handle = DECK_MTL4_OBJ_HANDLE(srcTex);
        DeckMTL4CmdSetTexture *t1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t1));
        t1->index = 1; t1->texture_handle = DECK_MTL4_OBJ_HANDLE(mid4);
        DeckMTL4CmdSetBytes *b0 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*b0) + sizeof(csPrm1));
        b0->index = 0; b0->length = sizeof(csPrm1); memcpy(b0 + 1, csPrm1, sizeof(csPrm1));
        DeckMTL4CmdDispatch *d1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d1));
        d1->gx = (uint32_t)(W / 8); d1->gy = (uint32_t)(H / 8); d1->gz = 1;

        /* Coalesced second compute segment carrying barrier flag semantics */
        DeckMTL4CmdBeginComputePass *cp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp2));
        cp2->coalesce = 1;
        cp2->wait_queue_stages = DECK_MTL4_STAGE_DISPATCH;
        cp2->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
        cp2->wait_visibility = DECK_MTL4_VIS_DEVICE;

        DeckMTL4CmdSetPSO *sp2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp2));
        sp2->pso = DECK_MTL4_OBJ_HANDLE(cpso2); sp2->tg_width = 8; sp2->tg_height = 8; sp2->tg_depth = 1;
        DeckMTL4CmdSetTexture *t2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t2));
        t2->index = 0; t2->texture_handle = DECK_MTL4_OBJ_HANDLE(mid4);
        DeckMTL4CmdSetTexture *t3 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t3));
        t3->index = 1; t3->texture_handle = DECK_MTL4_OBJ_HANDLE(out4);
        DeckMTL4CmdSetBytes *b1 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*b1) + sizeof(csPrm2));
        b1->index = 0; b1->length = sizeof(csPrm2); memcpy(b1 + 1, csPrm2, sizeof(csPrm2));
        DeckMTL4CmdDispatch *d2 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d2));
        d2->gx = (uint32_t)(W / 8); d2->gy = (uint32_t)(H / 8); d2->gz = 1;

        DeckMTL4CmdBeginComputePass *cp3 = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp3));
        cp3->coalesce = 1;
        cp3->wait_queue_stages = DECK_MTL4_STAGE_DISPATCH;
        cp3->wait_before_stages = DECK_MTL4_STAGE_BLIT;
        cp3->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdCopyT2B *cpy = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*cpy));
        cpy->src_texture = DECK_MTL4_OBJ_HANDLE(out4);
        cpy->size_w = W; cpy->size_h = H; cpy->size_d = 1;
        cpy->dst_buffer = DECK_MTL4_OBJ_HANDLE(rb4);
        cpy->bytes_per_row = (uint32_t)(W * 4);
        cpy->bytes_per_image = (uint32_t)NBYTES;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

        deck_mtl4_queue_reset_stats(q4);
        DeckMTL4BatchReq req = {0};
        req.cmds_ptr = (uint64_t)(uintptr_t)bb.buf;
        req.cmds_bytes = (uint64_t)bb.used;
        req.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE | DECK_MTL4_BATCH_FLAG_MEASURE_GPU;
        req.signal_event_handle = DECK_MTL4_OBJ_HANDLE(ev);
        req.signal_value = 101u;
        assert(deck_mtl4_execute_batch(q4, &req) == 1);

        DeckMTL4Stats st = {0};
        deck_mtl4_queue_get_stats(q4, &st);
        assert(st.compute_encoders == 1);
        assert(st.intra_encoder_barriers >= 2);
        assert(memcmp(rb3.contents, rb4.contents, NBYTES) == 0);
        deck_mtl4_bb_destroy(&bb);
    }

    /* 3. Inter-batch queue barrier correctness (async batch 1 -> immediate batch 2) */
    id<MTLTexture> mid4b = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, tUse);
    id<MTLTexture> out4b = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, 1, MTLStorageModePrivate, tUse);
    id<MTLBuffer> rb4b = [dev newBufferWithLength:NBYTES options:MTLResourceStorageModeShared];
    {
        DeckMTL4BatchBuilder bb1, bb2;
        deck_mtl4_bb_init_heap(&bb1, 4096);
        deck_mtl4_bb_init_heap(&bb2, 4096);

        DeckMTL4CmdBeginComputePass *cp1 = deck_mtl4_bb_append(&bb1, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp1));
        cp1->wait_queue_stages = DECK_MTL4_STAGE_ALL;
        cp1->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
        cp1->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdSetPSO *sp1 = deck_mtl4_bb_append(&bb1, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp1));
        sp1->pso = DECK_MTL4_OBJ_HANDLE(cpso1); sp1->tg_width = 8; sp1->tg_height = 8; sp1->tg_depth = 1;
        DeckMTL4CmdSetTexture *t0 = deck_mtl4_bb_append(&bb1, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t0));
        t0->index = 0; t0->texture_handle = DECK_MTL4_OBJ_HANDLE(srcTex);
        DeckMTL4CmdSetTexture *t1 = deck_mtl4_bb_append(&bb1, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t1));
        t1->index = 1; t1->texture_handle = DECK_MTL4_OBJ_HANDLE(mid4b);
        DeckMTL4CmdSetBytes *b0 = deck_mtl4_bb_append(&bb1, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*b0) + sizeof(csPrm1));
        b0->index = 0; b0->length = sizeof(csPrm1); memcpy(b0 + 1, csPrm1, sizeof(csPrm1));
        DeckMTL4CmdDispatch *d1 = deck_mtl4_bb_append(&bb1, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d1));
        d1->gx = (uint32_t)(W / 8); d1->gy = (uint32_t)(H / 8); d1->gz = 1;
        deck_mtl4_bb_append(&bb1, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4CmdBeginComputePass *cp2 = deck_mtl4_bb_append(&bb2, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp2));
        cp2->coalesce = 1;
        cp2->wait_queue_stages = DECK_MTL4_STAGE_ALL;
        cp2->wait_before_stages = DECK_MTL4_STAGE_DISPATCH;
        cp2->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdSetPSO *sp2 = deck_mtl4_bb_append(&bb2, DECK_MTL4_OP_COMPUTE_SET_PSO, sizeof(*sp2));
        sp2->pso = DECK_MTL4_OBJ_HANDLE(cpso2); sp2->tg_width = 8; sp2->tg_height = 8; sp2->tg_depth = 1;
        DeckMTL4CmdSetTexture *t2 = deck_mtl4_bb_append(&bb2, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t2));
        t2->index = 0; t2->texture_handle = DECK_MTL4_OBJ_HANDLE(mid4b);
        DeckMTL4CmdSetTexture *t3 = deck_mtl4_bb_append(&bb2, DECK_MTL4_OP_COMPUTE_SET_TEXTURE, sizeof(*t3));
        t3->index = 1; t3->texture_handle = DECK_MTL4_OBJ_HANDLE(out4b);
        DeckMTL4CmdSetBytes *b1 = deck_mtl4_bb_append(&bb2, DECK_MTL4_OP_COMPUTE_SET_BYTES, sizeof(*b1) + sizeof(csPrm2));
        b1->index = 0; b1->length = sizeof(csPrm2); memcpy(b1 + 1, csPrm2, sizeof(csPrm2));
        DeckMTL4CmdDispatch *d2 = deck_mtl4_bb_append(&bb2, DECK_MTL4_OP_COMPUTE_DISPATCH, sizeof(*d2));
        d2->gx = (uint32_t)(W / 8); d2->gy = (uint32_t)(H / 8); d2->gz = 1;
        DeckMTL4CmdBeginComputePass *cp3 = deck_mtl4_bb_append(&bb2, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(*cp3));
        cp3->coalesce = 1;
        cp3->wait_queue_stages = DECK_MTL4_STAGE_DISPATCH;
        cp3->wait_before_stages = DECK_MTL4_STAGE_BLIT;
        cp3->wait_visibility = DECK_MTL4_VIS_DEVICE;
        DeckMTL4CmdCopyT2B *cpy = deck_mtl4_bb_append(&bb2, DECK_MTL4_OP_COPY_TEXTURE_TO_BUFFER, sizeof(*cpy));
        cpy->src_texture = DECK_MTL4_OBJ_HANDLE(out4b);
        cpy->size_w = W; cpy->size_h = H; cpy->size_d = 1;
        cpy->dst_buffer = DECK_MTL4_OBJ_HANDLE(rb4b);
        cpy->bytes_per_row = (uint32_t)(W * 4);
        cpy->bytes_per_image = (uint32_t)NBYTES;
        deck_mtl4_bb_append(&bb2, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4BatchReq r1 = {0};
        r1.cmds_ptr = (uint64_t)(uintptr_t)bb1.buf; r1.cmds_bytes = (uint64_t)bb1.used;
        r1.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY; /* async! */
        r1.signal_event_handle = DECK_MTL4_OBJ_HANDLE(ev);
        r1.signal_value = 102u;
        assert(deck_mtl4_execute_batch(q4, &r1) == 1);

        DeckMTL4BatchReq r2 = {0};
        r2.cmds_ptr = (uint64_t)(uintptr_t)bb2.buf; r2.cmds_bytes = (uint64_t)bb2.used;
        r2.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE | DECK_MTL4_BATCH_FLAG_MEASURE_GPU;
        r2.signal_event_handle = DECK_MTL4_OBJ_HANDLE(ev);
        r2.signal_value = 103u;
        assert(deck_mtl4_execute_batch(q4, &r2) == 1);
        assert(memcmp(rb3.contents, rb4b.contents, NBYTES) == 0);
        deck_mtl4_bb_destroy(&bb1);
        deck_mtl4_bb_destroy(&bb2);
    }

    /* 4. Async MTL4CommitFeedback timing & lookup_serial */
    assert(sizeof(DeckMTL4FeedbackQuery) == 120u);
    DeckMTL4FeedbackQuery fq;
    memset(&fq, 0, sizeof(fq));
    fq.lookup_serial = 101u;
    for (int tries = 0; tries < 500; tries++) {
        memset(&fq, 0, sizeof(fq));
        fq.lookup_serial = 101u;
        deck_mtl4_queue_get_feedback(q4, &fq);
        if (fq.lookup_found && fq.batches_completed >= 3) break;
        usleep(1000);
    }
    assert(fq.batches_completed >= 3);
    assert(fq.batches_gpu_errors == 0);
    assert(fq.batches_silent_stalls == 0);
    assert(fq.faulted == 0);
    assert(fq.lookup_found == 1);
    assert(fq.lookup_error_code == 0);
    assert(fq.lookup_gpu_start_s > 0.0 && fq.lookup_gpu_end_s >= fq.lookup_gpu_start_s);
    assert(fq.total_gpu_ns > 0);

    /* 5. Fault circuit-breaker rejects subsequent batches with DECK_MTL4_FB_DISABLED */
    atomic_store_explicit(&q4->fb->faulted, 1u, memory_order_release);
    {
        uint8_t dummy[8] = {0};
        DeckMTL4CmdHeader *dh = (DeckMTL4CmdHeader *)dummy;
        dh->op = DECK_MTL4_OP_NOP; dh->size = 8;
        DeckMTL4BatchReq rf = {0};
        rf.cmds_ptr = (uint64_t)(uintptr_t)dummy;
        rf.cmds_bytes = 8;
        assert(deck_mtl4_execute_batch(q4, &rf) == 0);
        assert(rf.out_fallback_reason == DECK_MTL4_FB_DISABLED);
    }
    deck_mtl4_queue_destroy(q4);
    printf("  PASS (default=OFF, coalesced+interbatch byte-exact, feedback completed=%llu timed=%llu gpu=%.3fms, circuit-breaker OK)\n",
           (unsigned long long)fq.batches_completed,
           (unsigned long long)fq.batches_gpu_timed,
           (double)fq.total_gpu_ns / 1e6);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        int correctnessOnly = 0;
        int benchOnly = 0;
        int mode = -1, limit = 0, rotate = 0, series = 0;
        const char *usage = "usage: DeckMetal4Test [--correctness-only | --bench-only | "
                            "--handoff 0|1|2|3|7|8|9|10|11|12|13|14|15|16 <1..1000000> [--rotate] [--series]]\n";
        for (int i = 1; i < argc; i++) {
            if (!strcmp(argv[i], "--correctness-only")) correctnessOnly = 1;
            else if (!strcmp(argv[i], "--bench-only")) benchOnly = 1;
            else if (!strcmp(argv[i], "--rotate")) rotate = 1;
            else if (!strcmp(argv[i], "--series")) series = 1;
            else if (!strcmp(argv[i], "--handoff") && mode == -1 && i + 2 < argc) {
                const char *variant = argv[++i];
                const char *iters = argv[++i];
                char *end;
                long n = strtol(iters, &end, 10);
                if (!strcmp(variant, "10")) mode = 10;
                else if (!strcmp(variant, "11")) mode = 11;
                else if (!strcmp(variant, "12")) mode = 12;
                else if (!strcmp(variant, "13")) mode = 13;
                else if (!strcmp(variant, "14")) mode = 14;
                else if (!strcmp(variant, "15")) mode = 15;
                else if (!strcmp(variant, "16")) mode = 16;
                else if (strlen(variant) == 1 && strchr("0123789", *variant)) mode = *variant - '0';
                if (mode < 0 || *end || n < 1 || n > 1000000) {
                    fputs(usage, stderr);
                    return 2;
                }
                limit = (int)n;
            } else {
                fputs(usage, stderr);
                return 2;
            }
        }
        if ((mode < 0 && (rotate || series)) || (mode >= 0 && (benchOnly || correctnessOnly)) ||
            (correctnessOnly && benchOnly)) {
            fputs(usage, stderr);
            return 2;
        }
        const char *dbg = getenv("MTL_DEBUG_LAYER");
        int validationMode = (dbg && strcmp(dbg, "0") != 0);

        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        assert(dev);
        id<MTLCommandQueue> q3 = [dev newCommandQueue];
        assert(q3);

        printf("=== DeckMetal4Test on %s (Metal4=%d, DebugLayer=%d) ===\n",
               dev.name.UTF8String, deck_mtl4_available(dev), validationMode);
        assert(deck_mtl4_available(dev) == 1);

        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:kTestShaders options:nil error:&err];
        if (!lib) { NSLog(@"Shader compile error: %@", err); abort(); }

        if (mode >= 0) {
            deck_mtl4_set_override_mode(DECK_MTL4_MODE_ON);
            int rc = test10_segmented_handoff(dev, q3, lib, mode, limit, rotate, series);
            deck_mtl4_set_override_mode(-1);
            return rc;
        }
        if (!benchOnly) {
            test1_caps_and_switch(dev);
            test2_multipass_render_compute_render(dev, q3, lib);
            test3_unified_copy_and_mipmaps(dev, q3);
            test4_allocator_ring_64_frames(dev, q3, lib);
            test5_argument_table_snapshots(dev, q3, lib);
            test6_graceful_fallback(dev, q3);
            test7_indirect_draw_and_dispatch(dev, q3, lib);
            test8_occlusion_visibility_queries(dev, q3, lib);
            test9_msaa4x_resolve_and_rect_clear(dev, q3, lib);
            if (test10_segmented_handoff(dev, q3, lib, 0, 16, 0, 0)) return 1;
            if (correctnessOnly) {
                const int modes[] = {2, 3, 8, 9, 10, 12, 13, 14, 15, 16};
                for (size_t i = 0; i < sizeof(modes) / sizeof(modes[0]); ++i) @autoreleasepool {
                    if (test10_segmented_handoff(dev, q3, lib, modes[i], 32, i % 2, 0)) return 1;
                }
            }
            test11_prepare_commit_and_concurrency(dev, q3, lib);
            test12_handle_cache_and_fx_probe(dev, q3, lib);
            test13_mtl4fx_temporal_inline(dev, q3, lib, validationMode);
            test14_wave13_stabilization(dev, q3, lib);
            printf("\nALL 14 CORRECTNESS TESTS PASSED!\n");
        }

        if (!correctnessOnly) {
            deck_mtl4_set_override_mode(DECK_MTL4_MODE_AUTO);
            bench1_16k_draws_16_psos(dev, q3, lib, validationMode);
            bench2_64_passes_interleaved(dev, q3, lib, validationMode);
            bench3_aaa_frame_simulation(dev, q3, lib, validationMode);
        }
    }
    return 0;
}
