/* SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 GeekerwanLab
 * Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
 *
 * Honest, anti-optimism end-to-end Metal 3 vs Metal 4 benchmark & verification
 * binary for GLaDiOS R&D.
 *
 * Anti-optimism invariants:
 *   1. ZERO pre-recorded DeckMTL4BatchBuilder streams; every frame builds real
 *      wmtcmd_* linked lists + DeckMTL4WmtSegment[] inside the timed window.
 *   2. ZERO pre-resolved gpuAddress / gpuResourceID shortcuts; every resource
 *      is bound by ObjC handle (stressing real hcache lookups & evictions).
 *   3. Fair Metal 3 baselines: no bogus fences on single-pass render, serial
 *      compute encoder coalescing where Metal 3 already keeps one encoder.
 *   4. Per-frame byte-exact checksum verification across ALL frames (including
 *      frame 0), using a readback ring so pipelined depth > 1 never stalls.
 *   5. Reports frame 0, init_ms, loop_ms, drain_ms, wall_ms, full per-frame
 *      SERIES, GPU feedback counts (done/timed/untimed/stalls/errors), and
 *      PE-equivalent admission & wasted-work counters.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

#define WINEMETAL_API
#include "winemetal.h"

#define DECK_MTL4_ENABLE_WMT_TRANSLATOR 1
#include "DeckMetal4Backend.h"

static NSString *const kBenchShaders = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"\n"
"struct Vert {\n"
"    float2 pos;\n"
"    float2 uv;\n"
"};\n"
"\n"
"struct VSOut {\n"
"    float4 pos [[position]];\n"
"    float2 uv;\n"
"};\n"
"\n"
"struct DrawXform {\n"
"    float4 rect; /* offset.xy, scale.zw */\n"
"};\n"
"\n"
"vertex VSOut vs_wmt(uint vid [[vertex_id]],\n"
"                    constant Vert *verts [[buffer(0)]],\n"
"                    constant DrawXform &xf [[buffer(1)]]) {\n"
"    VSOut o;\n"
"    float2 p = verts[vid].pos * xf.rect.zw + xf.rect.xy;\n"
"    o.pos = float4(p, 0.0f, 1.0f);\n"
"    o.uv = verts[vid].uv;\n"
"    return o;\n"
"}\n"
"\n"
"fragment float4 fs_wmt(VSOut in [[stage_in]],\n"
"                       texture2d<float> tex [[texture(0)]],\n"
"                       sampler smp [[sampler(0)]],\n"
"                       constant float4 &tint [[buffer(0)]],\n"
"                       constant float4 &dynC [[buffer(1)]]) {\n"
"    float4 s = tex.sample(smp, in.uv);\n"
"    return clamp(s * tint * dynC, 0.0f, 1.0f);\n"
"}\n"
"\n"
"kernel void cs_step1(texture2d<float, access::read> inTex [[texture(0)]],\n"
"                     texture2d<float, access::write> outTex [[texture(1)]],\n"
"                     constant float4 &p [[buffer(0)]],\n"
"                     uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x < outTex.get_width() && gid.y < outTex.get_height()) {\n"
"        float4 c = inTex.read(gid);\n"
"        float4 r = clamp(float4(c.b * p.x + p.w, c.r * p.y + 0.04f, c.g * p.z + 0.08f, 1.0f), 0.0f, 1.0f);\n"
"        outTex.write(r, gid);\n"
"    }\n"
"}\n"
"\n"
"kernel void cs_step2(texture2d<float, access::read> inTex [[texture(0)]],\n"
"                     texture2d<float, access::write> outTex [[texture(1)]],\n"
"                     constant float4 &w [[buffer(0)]],\n"
"                     uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x < outTex.get_width() && gid.y < outTex.get_height()) {\n"
"        uint2 nb = uint2((gid.x + 1u) % inTex.get_width(), gid.y);\n"
"        float4 a = inTex.read(gid);\n"
"        float4 b = inTex.read(nb);\n"
"        float4 o = clamp(a * w.x + b * w.y + float4(w.z, w.w, 0.02f, 1.0f), 0.0f, 1.0f);\n"
"        o.a = 1.0f;\n"
"        outTex.write(o, gid);\n"
"    }\n"
"}\n"
"\n"
"kernel void cs_heavy_spin(device uint32_t *outBuf [[buffer(0)]],\n"
"                          constant uint4 &cfg [[buffer(1)]],\n"
"                          uint gid [[thread_position_in_grid]]) {\n"
"    if (gid < cfg.x) {\n"
"        uint32_t v = cfg.y ^ (gid * 2654435761u);\n"
"        for (uint i = 0; i < cfg.z; i++) {\n"
"            v = (v ^ (v >> 13)) * 1274126177u + i + cfg.w;\n"
"        }\n"
"        outBuf[gid] = v;\n"
"    }\n"
"}\n"
"\n"
"kernel void cs_burst_mix(device const uint32_t *inBuf [[buffer(0)]],\n"
"                         device uint32_t *outBuf [[buffer(1)]],\n"
"                         constant uint4 &cfg [[buffer(2)]],\n"
"                         uint gid [[thread_position_in_grid]]) {\n"
"    if (gid < cfg.x) {\n"
"        uint32_t v = inBuf[gid];\n"
"        v = (v ^ (gid * 2654435761u + cfg.y)) * 1274126177u + cfg.z;\n"
"        v ^= (v >> 15);\n"
"        outBuf[gid] = v;\n"
"    }\n"
"}\n"
"\n"
"kernel void cs_burst_fold(device const uint32_t *b0 [[buffer(0)]],\n"
"                          device const uint32_t *b1 [[buffer(1)]],\n"
"                          device const uint32_t *b2 [[buffer(2)]],\n"
"                          device const uint32_t *b3 [[buffer(3)]],\n"
"                          device const uint32_t *b4 [[buffer(4)]],\n"
"                          device const uint32_t *b5 [[buffer(5)]],\n"
"                          device const uint32_t *b6 [[buffer(6)]],\n"
"                          device const uint32_t *b7 [[buffer(7)]],\n"
"                          device uint32_t *sumBuf [[buffer(8)]],\n"
"                          constant uint4 &cfg [[buffer(9)]],\n"
"                          uint gid [[thread_position_in_grid]]) {\n"
"    if (gid < cfg.x) {\n"
"        uint32_t acc = cfg.y ^ (gid * 2246822519u);\n"
"        uint stride = cfg.x;\n"
"        for (uint s = 0; s < cfg.z; s++) {\n"
"            uint idx = gid + s * stride;\n"
"            acc = ((acc << 5)  | (acc >> 27)) ^ (b0[idx] * 3u);\n"
"            acc = ((acc << 7)  | (acc >> 25)) ^ (b1[idx] * 5u);\n"
"            acc = ((acc << 11) | (acc >> 21)) ^ (b2[idx] * 7u);\n"
"            acc = ((acc << 13) | (acc >> 19)) ^ (b3[idx] * 11u);\n"
"            acc = ((acc << 17) | (acc >> 15)) ^ (b4[idx] * 13u);\n"
"            acc = ((acc << 19) | (acc >> 13)) ^ (b5[idx] * 17u);\n"
"            acc = ((acc << 23) | (acc >> 9))  ^ (b6[idx] * 19u);\n"
"            acc = ((acc << 3)  | (acc >> 29)) ^ (b7[idx] * 23u);\n"
"        }\n"
"        sumBuf[gid] = acc;\n"
"    }\n"
"}\n";

typedef struct BenchVert {
    float x, y, u, v;
} BenchVert;

typedef struct BenchArena {
    uint8_t *base;
    size_t   cap;
    size_t   used;
} BenchArena;

static void arena_init(BenchArena *a, size_t cap) {
    a->base = (uint8_t *)malloc(cap);
    assert(a->base != NULL);
    a->cap = cap;
    a->used = 0;
}

static void arena_reset(BenchArena *a) {
    a->used = 0;
}

static void arena_destroy(BenchArena *a) {
    free(a->base);
    a->base = NULL;
    a->cap = 0;
    a->used = 0;
}

static void *arena_alloc(BenchArena *a, size_t bytes) {
    size_t sz = (bytes + 15u) & ~(size_t)15u;
    if (a->used + sz > a->cap) {
        fprintf(stderr, "BenchArena overflow: used=%zu need=%zu cap=%zu\n", a->used, sz, a->cap);
        abort();
    }
    void *p = a->base + a->used;
    memset(p, 0, sz);
    a->used += sz;
    return p;
}

typedef struct WmtChain {
    struct wmtcmd_base *head;
    struct wmtcmd_base *tail;
} WmtChain;

static inline void wmt_chain_push(WmtChain *ch, void *cmd) {
    struct wmtcmd_base *b = (struct wmtcmd_base *)cmd;
    b->next.ptr = NULL;
    if (ch->tail) ch->tail->next.ptr = b;
    else ch->head = b;
    ch->tail = b;
}

static uint64_t fnv1a_64(const void *data, size_t n) {
    const uint8_t *p = (const uint8_t *)data;
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; i < n; i++) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static id<MTLTexture> make_tex2d(id<MTLDevice> dev, NSUInteger w, NSUInteger h,
                                 MTLPixelFormat pf, MTLStorageMode storage, MTLTextureUsage usage) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pf width:w height:h mipmapped:NO];
    td.storageMode = storage;
    td.usage = usage;
    id<MTLTexture> t = [dev newTextureWithDescriptor:td];
    assert(t != nil);
    return t;
}

static id<MTLSamplerState> make_sampler(id<MTLDevice> dev, MTLSamplerMinMagFilter f) {
    MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
    sd.minFilter = f;
    sd.magFilter = f;
    sd.sAddressMode = MTLSamplerAddressModeRepeat;
    sd.tAddressMode = MTLSamplerAddressModeRepeat;
    sd.supportArgumentBuffers = YES;
    id<MTLSamplerState> s = [dev newSamplerStateWithDescriptor:sd];
    DECK_MTL4_LOCAL_RELEASE(sd);
    assert(s != nil && s.gpuResourceID._impl != 0);
    return s;
}

static id<MTLRenderPipelineState> make_rpso(id<MTLDevice> dev, id<MTLLibrary> lib,
                                            BOOL blend, MTLBlendOperation op,
                                            MTLBlendFactor srcF, MTLBlendFactor dstF,
                                            MTLColorWriteMask mask) {
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
    id<MTLFunction> vf = [lib newFunctionWithName:@"vs_wmt"];
    id<MTLFunction> ff = [lib newFunctionWithName:@"fs_wmt"];
    assert(vf && ff);
    d.vertexFunction = vf;
    d.fragmentFunction = ff;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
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
    DECK_MTL4_LOCAL_RELEASE(vf);
    DECK_MTL4_LOCAL_RELEASE(ff);
    DECK_MTL4_LOCAL_RELEASE(d);
    if (!pso) { NSLog(@"Render PSO error: %@", err); abort(); }
    return pso;
}

static id<MTLComputePipelineState> make_cpso(id<MTLDevice> dev, id<MTLLibrary> lib, NSString *name) {
    id<MTLFunction> fn = [lib newFunctionWithName:name];
    assert(fn != nil);
    NSError *err = nil;
    id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithFunction:fn error:&err];
    DECK_MTL4_LOCAL_RELEASE(fn);
    if (!pso) { NSLog(@"Compute PSO error: %@", err); abort(); }
    return pso;
}

/* ---- Fair Metal 3 WMT Segment Replay (mirrors winemetal_unix.c) --------- */
static void encode_wmt_render_m3(id<MTLRenderCommandEncoder> renc, const struct wmtcmd_base *head) {
    for (const struct wmtcmd_base *c = head; c; c = (const struct wmtcmd_base *)c->next.ptr) {
        switch ((enum WMTRenderCommandType)c->type) {
        case WMTRenderCommandNop:
            break;
        case WMTRenderCommandSetPSO: {
            const struct wmtcmd_render_setpso *s = (const struct wmtcmd_render_setpso *)c;
            [renc setRenderPipelineState:DECK_MTL4_HANDLE_OBJ(s->pso)];
            break;
        }
        case WMTRenderCommandSetViewport: {
            const struct wmtcmd_render_setviewport *s = (const struct wmtcmd_render_setviewport *)c;
            MTLViewport vp = {
                s->viewport.originX, s->viewport.originY,
                s->viewport.width, s->viewport.height,
                s->viewport.znear, s->viewport.zfar
            };
            [renc setViewport:vp];
            break;
        }
        case WMTRenderCommandSetVertexBuffer: {
            const struct wmtcmd_render_setbuffer *s = (const struct wmtcmd_render_setbuffer *)c;
            [renc setVertexBuffer:DECK_MTL4_HANDLE_OBJ(s->buffer) offset:(NSUInteger)s->offset atIndex:s->index];
            break;
        }
        case WMTRenderCommandSetFragmentBuffer: {
            const struct wmtcmd_render_setbuffer *s = (const struct wmtcmd_render_setbuffer *)c;
            [renc setFragmentBuffer:DECK_MTL4_HANDLE_OBJ(s->buffer) offset:(NSUInteger)s->offset atIndex:s->index];
            break;
        }
        case WMTRenderCommandSetVertexBufferOffset: {
            const struct wmtcmd_render_setbufferoffset *s = (const struct wmtcmd_render_setbufferoffset *)c;
            [renc setVertexBufferOffset:(NSUInteger)s->offset atIndex:s->index];
            break;
        }
        case WMTRenderCommandSetFragmentBufferOffset: {
            const struct wmtcmd_render_setbufferoffset *s = (const struct wmtcmd_render_setbufferoffset *)c;
            [renc setFragmentBufferOffset:(NSUInteger)s->offset atIndex:s->index];
            break;
        }
        case WMTRenderCommandSetFragmentBytes: {
            const struct wmtcmd_render_setbytes *s = (const struct wmtcmd_render_setbytes *)c;
            [renc setFragmentBytes:s->bytes.ptr length:(NSUInteger)s->length atIndex:s->index];
            break;
        }
        case WMTRenderCommandSetFragmentTexture: {
            const struct wmtcmd_render_settexture *s = (const struct wmtcmd_render_settexture *)c;
            [renc setFragmentTexture:DECK_MTL4_HANDLE_OBJ(s->texture) atIndex:s->index];
            break;
        }
        case WMTRenderCommandSetFragmentSamplerState: {
            const struct wmtcmd_render_setsamplerstate *s = (const struct wmtcmd_render_setsamplerstate *)c;
            [renc setFragmentSamplerState:DECK_MTL4_HANDLE_OBJ(s->sampler) atIndex:s->index];
            break;
        }
        case WMTRenderCommandDraw: {
            const struct wmtcmd_render_draw *s = (const struct wmtcmd_render_draw *)c;
            [renc drawPrimitives:(MTLPrimitiveType)s->primitive_type
                     vertexStart:(NSUInteger)s->vertex_start
                     vertexCount:(NSUInteger)s->vertex_count
                   instanceCount:(NSUInteger)(s->instance_count ? s->instance_count : 1u)
                    baseInstance:(NSUInteger)s->base_instance];
            break;
        }
        default:
            fprintf(stderr, "Unsupported render WMT op %u in M3 replay\n", (unsigned)c->type);
            abort();
        }
    }
}

static void encode_wmt_compute_m3(id<MTLComputeCommandEncoder> cenc, const struct wmtcmd_base *head, MTLSize *cur_tg) {
    for (const struct wmtcmd_base *c = head; c; c = (const struct wmtcmd_base *)c->next.ptr) {
        switch ((enum WMTComputeCommandType)c->type) {
        case WMTComputeCommandNop:
            break;
        case WMTComputeCommandSetPSO: {
            const struct wmtcmd_compute_setpso *s = (const struct wmtcmd_compute_setpso *)c;
            [cenc setComputePipelineState:DECK_MTL4_HANDLE_OBJ(s->pso)];
            *cur_tg = MTLSizeMake((NSUInteger)s->threadgroup_size.width,
                                  (NSUInteger)s->threadgroup_size.height,
                                  (NSUInteger)s->threadgroup_size.depth);
            break;
        }
        case WMTComputeCommandSetBuffer: {
            const struct wmtcmd_compute_setbuffer *s = (const struct wmtcmd_compute_setbuffer *)c;
            [cenc setBuffer:DECK_MTL4_HANDLE_OBJ(s->buffer) offset:(NSUInteger)s->offset atIndex:s->index];
            break;
        }
        case WMTComputeCommandSetBytes: {
            const struct wmtcmd_compute_setbytes *s = (const struct wmtcmd_compute_setbytes *)c;
            [cenc setBytes:s->bytes.ptr length:(NSUInteger)s->length atIndex:s->index];
            break;
        }
        case WMTComputeCommandSetTexture: {
            const struct wmtcmd_compute_settexture *s = (const struct wmtcmd_compute_settexture *)c;
            [cenc setTexture:DECK_MTL4_HANDLE_OBJ(s->texture) atIndex:s->index];
            break;
        }
        case WMTComputeCommandDispatch: {
            const struct wmtcmd_compute_dispatch *s = (const struct wmtcmd_compute_dispatch *)c;
            [cenc dispatchThreadgroups:MTLSizeMake((NSUInteger)s->size.width,
                                                   (NSUInteger)s->size.height,
                                                   (NSUInteger)s->size.depth)
                 threadsPerThreadgroup:*cur_tg];
            break;
        }
        default:
            fprintf(stderr, "Unsupported compute WMT op %u in M3 replay\n", (unsigned)c->type);
            abort();
        }
    }
}

static void encode_wmt_blit_m3(id<MTLBlitCommandEncoder> benc, const struct wmtcmd_base *head) {
    for (const struct wmtcmd_base *c = head; c; c = (const struct wmtcmd_base *)c->next.ptr) {
        switch ((enum WMTBlitCommandType)c->type) {
        case WMTBlitCommandNop:
            break;
        case WMTBlitCommandCopyFromTextureToTexture: {
            const struct wmtcmd_blit_copy_from_texture_to_texture *s = (const struct wmtcmd_blit_copy_from_texture_to_texture *)c;
            [benc copyFromTexture:DECK_MTL4_HANDLE_OBJ(s->src)
                      sourceSlice:(NSUInteger)s->src_slice
                      sourceLevel:(NSUInteger)s->src_level
                     sourceOrigin:MTLOriginMake((NSUInteger)s->src_origin.x, (NSUInteger)s->src_origin.y, (NSUInteger)s->src_origin.z)
                       sourceSize:MTLSizeMake((NSUInteger)s->src_size.width, (NSUInteger)s->src_size.height, (NSUInteger)s->src_size.depth)
                        toTexture:DECK_MTL4_HANDLE_OBJ(s->dst)
                 destinationSlice:(NSUInteger)s->dst_slice
                 destinationLevel:(NSUInteger)s->dst_level
                destinationOrigin:MTLOriginMake((NSUInteger)s->dst_origin.x, (NSUInteger)s->dst_origin.y, (NSUInteger)s->dst_origin.z)];
            break;
        }
        case WMTBlitCommandCopyFromTextureToBuffer: {
            const struct wmtcmd_blit_copy_from_texture_to_buffer *s = (const struct wmtcmd_blit_copy_from_texture_to_buffer *)c;
            [benc copyFromTexture:DECK_MTL4_HANDLE_OBJ(s->src)
                      sourceSlice:(NSUInteger)s->slice
                      sourceLevel:(NSUInteger)s->level
                     sourceOrigin:MTLOriginMake((NSUInteger)s->origin.x, (NSUInteger)s->origin.y, (NSUInteger)s->origin.z)
                       sourceSize:MTLSizeMake((NSUInteger)s->size.width, (NSUInteger)s->size.height, (NSUInteger)s->size.depth)
                         toBuffer:DECK_MTL4_HANDLE_OBJ(s->dst)
                destinationOffset:(NSUInteger)s->offset
           destinationBytesPerRow:(NSUInteger)s->bytes_per_row
         destinationBytesPerImage:(NSUInteger)s->bytes_per_image
                          options:(MTLBlitOption)s->options];
            break;
        }
        case WMTBlitCommandFillBuffer: {
            const struct wmtcmd_blit_fillbuffer *s = (const struct wmtcmd_blit_fillbuffer *)c;
            [benc fillBuffer:DECK_MTL4_HANDLE_OBJ(s->buffer)
                       range:NSMakeRange((NSUInteger)s->offset, (NSUInteger)s->length)
                       value:s->value];
            break;
        }
        case WMTBlitCommandCopyFromBufferToBuffer: {
            const struct wmtcmd_blit_copy_from_buffer_to_buffer *s = (const struct wmtcmd_blit_copy_from_buffer_to_buffer *)c;
            [benc copyFromBuffer:DECK_MTL4_HANDLE_OBJ(s->src)
                    sourceOffset:(NSUInteger)s->src_offset
                        toBuffer:DECK_MTL4_HANDLE_OBJ(s->dst)
               destinationOffset:(NSUInteger)s->dst_offset
                            size:(NSUInteger)s->copy_length];
            break;
        }
        default:
            fprintf(stderr, "Unsupported blit WMT op %u in M3 replay\n", (unsigned)c->type);
            abort();
        }
    }
}

/* Fair M3 replay of DeckMTL4WmtSegment[]: coalesces consecutive COMPUTE
 * segments into ONE serial MTLComputeCommandEncoder and consecutive BLIT
 * segments into ONE serial MTLBlitCommandEncoder (no strawman split). */
static void encode_wmt_segments_m3(id<MTLCommandBuffer> cb, const DeckMTL4WmtSegment *segs, uint32_t count) {
    id<MTLComputeCommandEncoder> cenc = nil;
    id<MTLBlitCommandEncoder> benc = nil;
    MTLSize cur_tg = MTLSizeMake(8, 8, 1);
    for (uint32_t i = 0; i < count; i++) {
        const DeckMTL4WmtSegment *seg = &segs[i];
        if (seg->kind == DECK_MTL4_WMT_SEG_COMPUTE) {
            if (benc) { [benc endEncoding]; benc = nil; }
            if (!cenc) {
                cenc = [cb computeCommandEncoder];
                assert(cenc != nil);
            }
            encode_wmt_compute_m3(cenc, (const struct wmtcmd_base *)(uintptr_t)seg->cmd_head_ptr, &cur_tg);
            continue;
        }
        if (seg->kind == DECK_MTL4_WMT_SEG_BLIT) {
            if (cenc) { [cenc endEncoding]; cenc = nil; }
            if (!benc) {
                benc = [cb blitCommandEncoder];
                assert(benc != nil);
            }
            encode_wmt_blit_m3(benc, (const struct wmtcmd_base *)(uintptr_t)seg->cmd_head_ptr);
            continue;
        }
        if (cenc) { [cenc endEncoding]; cenc = nil; }
        if (benc) { [benc endEncoding]; benc = nil; }
        if (seg->kind == DECK_MTL4_WMT_SEG_RENDER) {
            const struct WMTRenderPassInfo *rpi = (const struct WMTRenderPassInfo *)(uintptr_t)seg->render_pass_ptr;
            MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
            for (int c = 0; c < 8; c++) {
                if (!rpi->colors[c].texture) continue;
                rpd.colorAttachments[c].texture = DECK_MTL4_HANDLE_OBJ(rpi->colors[c].texture);
                rpd.colorAttachments[c].loadAction = (MTLLoadAction)rpi->colors[c].load_action;
                rpd.colorAttachments[c].storeAction = (MTLStoreAction)rpi->colors[c].store_action;
                rpd.colorAttachments[c].clearColor = MTLClearColorMake(
                    rpi->colors[c].clear_color.r, rpi->colors[c].clear_color.g,
                    rpi->colors[c].clear_color.b, rpi->colors[c].clear_color.a);
            }
            id<MTLRenderCommandEncoder> renc = [cb renderCommandEncoderWithDescriptor:rpd];
            assert(renc != nil);
            encode_wmt_render_m3(renc, (const struct wmtcmd_base *)(uintptr_t)seg->cmd_head_ptr);
            [renc endEncoding];
        }
    }
    if (cenc) [cenc endEncoding];
    if (benc) [benc endEncoding];
}

static int submit_wmt_m4(DeckMTL4Queue *q4, DeckMTL4WmtSegment *segs, uint32_t nseg,
                         uint32_t flags, int split_mode,
                         id<MTLEvent> wait_ev, uint64_t wait_val,
                         id<MTLSharedEvent> sig_ev, uint64_t sig_val) {
    DeckMTL4WmtBatchReq wr;
    memset(&wr, 0, sizeof(wr));
    wr.segments_ptr = (uint64_t)(uintptr_t)segs;
    wr.segment_count = nseg;
    wr.flags = flags;
    if (!split_mode) {
        wr.wait_event_handle = wait_ev ? DECK_MTL4_OBJ_HANDLE(wait_ev) : 0;
        wr.wait_value = wait_val;
        wr.signal_event_handle = sig_ev ? DECK_MTL4_OBJ_HANDLE(sig_ev) : 0;
        wr.signal_value = sig_val;
        return deck_mtl4_execute_wmt_batch(q4, &wr);
    }
    uint32_t tok = deck_mtl4_prepare_wmt_batch(q4, &wr);
    if (!tok) return 0;
    DeckMTL4CommitPreparedReq cr;
    memset(&cr, 0, sizeof(cr));
    cr.prepared_token = tok;
    cr.wait_event_handle = wait_ev ? DECK_MTL4_OBJ_HANDLE(wait_ev) : 0;
    cr.wait_value = wait_val;
    cr.signal_event_handle = sig_ev ? DECK_MTL4_OBJ_HANDLE(sig_ev) : 0;
    cr.signal_value = sig_val;
    if (!deck_mtl4_commit_prepared(q4, &cr)) {
        cr.flags = DECK_MTL4_COMMIT_FLAG_CANCEL;
        deck_mtl4_commit_prepared(q4, &cr);
        return 0;
    }
    return 1;
}

typedef struct BenchReport {
    const char *workload;
    const char *variant;
    const char *schedule;
    int target;
    int completed;
    int depth;
    int draws;
    int validate;
    int bad_frames;
    int gpu_errors;
    int faulted;
    uint64_t m4_done;
    uint64_t m4_timed;
    uint64_t m4_untimed;
    uint64_t raw_fb_stalls;
    int stalled_frames;
    int over100;
    int near4s;
    double frame0_ms;
    double init_ms;
    double loop_ms;
    double drain_ms;
    double wall_ms;
    double cpu_encode_sum_ms;
    double gpu_sum_ms;
    uint64_t alloc_waits;
    uint64_t alloc_resets;
    uint64_t candidates;
    uint64_t m4_admitted;
    uint64_t m3_replayed;
    uint64_t precheck_reject;
    uint64_t lock_reject;
    uint64_t wasted_prepares;
    uint64_t prepare_cancels;
    uint64_t intra_barriers;
    uint64_t queue_barriers;
    uint64_t pega_cost_reject;
    int unique_bufs;
    int pega_min_score;
    int work_score;
    int cold_ref;
    uint64_t peak_rss_kb;
} BenchReport;

static uint64_t bench_peak_rss_kb(void) {
    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) != 0) return 0;
#if defined(__APPLE__)
    return (uint64_t)ru.ru_maxrss / 1024u;
#else
    return (uint64_t)ru.ru_maxrss;
#endif
}

static void emit_report(const BenchReport *r, const double *series, int count, int emit_series) {
    uint64_t peak_rss_kb = r->peak_rss_kb ? r->peak_rss_kb : bench_peak_rss_kb();
    printf("BENCH_RESULT workload=%s variant=%s schedule=%s n=%d target=%d depth=%d draws=%d "
           "validate=%d mrc=%d bad_frames=%d gpu_errors=%d faulted=%d "
           "m4_done=%llu m4_timed=%llu m4_untimed=%llu raw_fb_stalls=%llu stalled_frames=%d "
           "over100=%d near4s=%d frame0_ms=%.6f init_ms=%.6f loop_ms=%.6f drain_ms=%.6f wall_ms=%.6f "
           "cpu_encode_sum_ms=%.6f gpu_sum_ms=%.6f alloc_waits=%llu alloc_resets=%llu "
           "candidates=%llu m4_admitted=%llu m3_replayed=%llu precheck_reject=%llu lock_reject=%llu "
           "wasted_prepares=%llu prepare_cancels=%llu intra_barriers=%llu queue_barriers=%llu "
           "pega_cost_reject=%llu unique_bufs=%d pega_min_score=%d work_score=%d "
           "cold_ref=%d peak_rss_kb=%llu\n",
           r->workload, r->variant, r->schedule, r->completed, r->target, r->depth, r->draws,
           r->validate, !DECK_MTL4_ARC, r->bad_frames, r->gpu_errors, r->faulted,
           (unsigned long long)r->m4_done, (unsigned long long)r->m4_timed, (unsigned long long)r->m4_untimed,
           (unsigned long long)r->raw_fb_stalls, r->stalled_frames,
           r->over100, r->near4s, r->frame0_ms, r->init_ms, r->loop_ms, r->drain_ms, r->wall_ms,
           r->cpu_encode_sum_ms, r->gpu_sum_ms,
           (unsigned long long)r->alloc_waits, (unsigned long long)r->alloc_resets,
           (unsigned long long)r->candidates, (unsigned long long)r->m4_admitted, (unsigned long long)r->m3_replayed,
           (unsigned long long)r->precheck_reject, (unsigned long long)r->lock_reject,
           (unsigned long long)r->wasted_prepares, (unsigned long long)r->prepare_cancels,
           (unsigned long long)r->intra_barriers, (unsigned long long)r->queue_barriers,
           (unsigned long long)r->pega_cost_reject, r->unique_bufs, r->pega_min_score, r->work_score,
           r->cold_ref, (unsigned long long)peak_rss_kb);
    if (emit_series) {
        for (int b = 0; b < count; b += 64) {
            printf("SERIES %d", b);
            for (int i = b; i < b + 64 && i < count; i++) printf(" %.6f", series[i]);
            putchar('\n');
        }
    }
    fflush(stdout);
}

/* =========================================================================
 * W1: End-to-End WMT Draw Scaling (real WMT chains + >512 handle working set)
 * ========================================================================= */
typedef struct W1BuildCtx {
    BenchArena *arena;
    NSUInteger W, H;
    size_t rb_bytes;
    int draws, working_set;
    uint64_t vbuf_h;
    uint64_t pso_h[16];
    uint64_t *xbuf_h;
    uint64_t *tbuf_h;
    uint64_t tex_h[4];
    uint64_t smp_h[2];
    uint64_t rt_h[16];
    uint64_t rb_h[16];
} W1BuildCtx;

static void build_w1_frame(const W1BuildCtx *ctx, int fidx, int slot,
                           struct WMTRenderPassInfo *rpOut, DeckMTL4WmtSegment *segsOut) {
    BenchArena *arena = ctx->arena;
    arena_reset(arena);
    int phase = fidx & 15;
    memset(rpOut, 0, sizeof(*rpOut));
    rpOut->colors[0].texture = ctx->rt_h[slot];
    rpOut->colors[0].load_action = WMTLoadActionClear;
    rpOut->colors[0].store_action = WMTStoreActionStore;
    rpOut->colors[0].clear_color.r = 0.02 + 0.01 * phase;
    rpOut->colors[0].clear_color.g = 0.03;
    rpOut->colors[0].clear_color.b = 0.05;
    rpOut->colors[0].clear_color.a = 1.0;

    WmtChain rch = {NULL, NULL};
    struct wmtcmd_render_setviewport *vp = arena_alloc(arena, sizeof(*vp));
    vp->type = WMTRenderCommandSetViewport;
    vp->viewport.width = (double)ctx->W; vp->viewport.height = (double)ctx->H; vp->viewport.zfar = 1.0;
    wmt_chain_push(&rch, vp);

    struct wmtcmd_render_setbuffer *vb = arena_alloc(arena, sizeof(*vb));
    vb->type = WMTRenderCommandSetVertexBuffer; vb->index = 0; vb->buffer = ctx->vbuf_h;
    wmt_chain_push(&rch, vb);

    for (int d = 0; d < ctx->draws; d++) {
        int p = (d + phase) & 15;
        int hidx = (d + phase * 17) % ctx->working_set;

        struct wmtcmd_render_setpso *sp = arena_alloc(arena, sizeof(*sp));
        sp->type = WMTRenderCommandSetPSO; sp->pso = ctx->pso_h[p];
        wmt_chain_push(&rch, sp);

        struct wmtcmd_render_setbuffer *xb = arena_alloc(arena, sizeof(*xb));
        xb->type = WMTRenderCommandSetVertexBuffer; xb->index = 1; xb->buffer = ctx->xbuf_h[hidx];
        wmt_chain_push(&rch, xb);

        struct wmtcmd_render_setbuffer *tb = arena_alloc(arena, sizeof(*tb));
        tb->type = WMTRenderCommandSetFragmentBuffer; tb->index = 0; tb->buffer = ctx->tbuf_h[hidx];
        wmt_chain_push(&rch, tb);

        float *dyn = arena_alloc(arena, 16);
        dyn[0] = 0.80f + 0.01f * (float)phase;
        dyn[1] = 0.90f - 0.008f * (float)(d & 7);
        dyn[2] = 0.85f + 0.01f * (float)((d + phase) & 3);
        dyn[3] = 0.75f;
        struct wmtcmd_render_setbytes *sb = arena_alloc(arena, sizeof(*sb));
        sb->type = WMTRenderCommandSetFragmentBytes; sb->index = 1; sb->length = 16; sb->bytes.ptr = dyn;
        wmt_chain_push(&rch, sb);

        struct wmtcmd_render_settexture *tx = arena_alloc(arena, sizeof(*tx));
        tx->type = WMTRenderCommandSetFragmentTexture; tx->index = 0; tx->texture = ctx->tex_h[(d + phase) & 3];
        wmt_chain_push(&rch, tx);

        struct wmtcmd_render_setsamplerstate *sm = arena_alloc(arena, sizeof(*sm));
        sm->type = WMTRenderCommandSetFragmentSamplerState; sm->index = 0; sm->sampler = ctx->smp_h[d & 1];
        wmt_chain_push(&rch, sm);

        struct wmtcmd_render_draw *dr = arena_alloc(arena, sizeof(*dr));
        dr->type = WMTRenderCommandDraw; dr->primitive_type = WMTPrimitiveTypeTriangle;
        dr->vertex_start = 0; dr->vertex_count = 3; dr->instance_count = 1;
        wmt_chain_push(&rch, dr);
    }

    WmtChain bch = {NULL, NULL};
    struct wmtcmd_blit_copy_from_texture_to_buffer *cp = arena_alloc(arena, sizeof(*cp));
    cp->type = WMTBlitCommandCopyFromTextureToBuffer;
    cp->src = ctx->rt_h[slot];
    cp->size.width = ctx->W; cp->size.height = ctx->H; cp->size.depth = 1;
    cp->dst = ctx->rb_h[slot];
    cp->bytes_per_row = (uint32_t)(ctx->W * 4);
    cp->bytes_per_image = (uint32_t)ctx->rb_bytes;
    wmt_chain_push(&bch, cp);

    segsOut[0] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_RENDER, .flags = 0,
                                       .render_pass_ptr = (uint64_t)(uintptr_t)rpOut,
                                       .cmd_head_ptr = (uint64_t)(uintptr_t)rch.head };
    segsOut[1] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_BLIT, .flags = 0,
                                       .render_pass_ptr = 0,
                                       .cmd_head_ptr = (uint64_t)(uintptr_t)bch.head };
}

static int run_w1(id<MTLDevice> dev, id<MTLLibrary> lib, const char *variant,
                  int frames, int draws, int depth, int working_set, int unique_buffers,
                  int auto_res, int cold_ref, int validate, int emit_series, uint64_t proc_start_ns) {
    const int is_m3 = !strcmp(variant, "m3");
    const int split_mode = !strcmp(variant, "m4_split");
    assert(is_m3 || !strcmp(variant, "m4_op58") || split_mode);
    const NSUInteger W = 128, H = 128;
    const size_t RB_BYTES = W * H * 4;
    const int RING = 16;
    if (depth < 1) depth = 1;
    if (depth > RING) depth = RING;
    /* Each index allocates 1 xbuf + 1 tbuf (2 distinct buffer handles).
     * --unique-buffers U targets exact U distinct buffer handles (pair_set = (U+1)/2),
     * preserving 100% backward compatibility with --working-set W when U == 0. */
    if (unique_buffers > 0) {
        working_set = (unique_buffers + 1) / 2;
    }
    if (working_set < 16) working_set = 16;

    static const struct {
        BOOL blend; MTLBlendOperation op; MTLBlendFactor sf, df; MTLColorWriteMask mask;
    } kPsoCfg[16] = {
        { NO,  MTLBlendOperationAdd,             MTLBlendFactorOne,                      MTLBlendFactorZero,                     MTLColorWriteMaskAll },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorSourceAlpha,              MTLBlendFactorOneMinusSourceAlpha,      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorOne,                      MTLBlendFactorOne,                      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationSubtract,        MTLBlendFactorSourceAlpha,              MTLBlendFactorOne,                      MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue },
        { YES, MTLBlendOperationReverseSubtract, MTLBlendFactorOneMinusSourceAlpha,      MTLBlendFactorOne,                      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationMin,             MTLBlendFactorOne,                      MTLBlendFactorOne,                      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationMax,             MTLBlendFactorOne,                      MTLBlendFactorOne,                      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorDestinationColor,         MTLBlendFactorSourceColor,              MTLColorWriteMaskRed | MTLColorWriteMaskGreen },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorSourceAlpha,              MTLBlendFactorOne,                      MTLColorWriteMaskGreen | MTLColorWriteMaskBlue },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorOneMinusDestinationColor, MTLBlendFactorSourceAlpha,              MTLColorWriteMaskRed | MTLColorWriteMaskBlue },
        { NO,  MTLBlendOperationAdd,             MTLBlendFactorOne,                      MTLBlendFactorZero,                     MTLColorWriteMaskRed | MTLColorWriteMaskAlpha },
        { NO,  MTLBlendOperationAdd,             MTLBlendFactorOne,                      MTLBlendFactorZero,                     MTLColorWriteMaskGreen | MTLColorWriteMaskAlpha },
        { NO,  MTLBlendOperationAdd,             MTLBlendFactorOne,                      MTLBlendFactorZero,                     MTLColorWriteMaskBlue | MTLColorWriteMaskAlpha },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorDestinationAlpha,         MTLBlendFactorOneMinusSourceAlpha,      MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorOne,                      MTLBlendFactorOneMinusSourceColor,      MTLColorWriteMaskAll },
        { YES, MTLBlendOperationAdd,             MTLBlendFactorSourceColor,              MTLBlendFactorOneMinusDestinationAlpha, MTLColorWriteMaskAll },
    };

    id<MTLCommandQueue> qRef = [dev newCommandQueue];
    id<MTLCommandQueue> q3 = cold_ref ? nil : qRef;
    id<MTLRenderPipelineState> psos[16];
    for (int i = 0; i < 16; i++)
        psos[i] = make_rpso(dev, lib, kPsoCfg[i].blend, kPsoCfg[i].op, kPsoCfg[i].sf, kPsoCfg[i].df, kPsoCfg[i].mask);

    BenchVert tri[3] = { {-0.08f, -0.08f, 0, 0}, {0.08f, -0.08f, 1, 0}, {0.0f, 0.08f, 0.5f, 1} };
    id<MTLBuffer> vbuf = [dev newBufferWithBytes:tri length:sizeof(tri) options:MTLResourceStorageModeShared];

    /* Distinct buffer handles (>512 by default) to honestly stress hcache lookup & eviction */
    void **xbufs = (void **)calloc((size_t)working_set, sizeof(void *));
    void **tbufs = (void **)calloc((size_t)working_set, sizeof(void *));
    uint64_t *xbuf_h = (uint64_t *)calloc((size_t)working_set, sizeof(uint64_t));
    uint64_t *tbuf_h = (uint64_t *)calloc((size_t)working_set, sizeof(uint64_t));
    for (int i = 0; i < working_set; i++) {
        float xf[4] = {
            ((float)(i & 15) / 15.0f) * 1.5f - 0.75f,
            ((float)((i >> 4) & 15) / 15.0f) * 1.5f - 0.75f,
            0.75f, 0.75f
        };
        float ti[4] = {
            (float)((i * 7 + 29) & 255) / 255.0f,
            (float)((i * 13 + 53) & 255) / 255.0f,
            (float)((i * 19 + 89) & 255) / 255.0f,
            0.35f
        };
        id<MTLBuffer> xb = [dev newBufferWithBytes:xf length:16 options:MTLResourceStorageModeShared];
        id<MTLBuffer> tb = [dev newBufferWithBytes:ti length:16 options:MTLResourceStorageModeShared];
        xbufs[i] = DECK_MTL4_STORE_RETAIN(xb);
        tbufs[i] = DECK_MTL4_STORE_RETAIN(tb);
        xbuf_h[i] = (uint64_t)(uintptr_t)xbufs[i];
        tbuf_h[i] = (uint64_t)(uintptr_t)tbufs[i];
        DECK_MTL4_LOCAL_RELEASE(xb);
        DECK_MTL4_LOCAL_RELEASE(tb);
    }

    id<MTLTexture> texs[4];
    for (int t = 0; t < 4; t++) {
        texs[t] = make_tex2d(dev, 4, 4, MTLPixelFormatRGBA8Unorm, MTLStorageModeShared, MTLTextureUsageShaderRead);
        uint8_t px[64];
        for (int k = 0; k < 16; k++) {
            px[k * 4 + 0] = (uint8_t)((t * 59 + k * 13 + 17) & 255);
            px[k * 4 + 1] = (uint8_t)((t * 41 + k * 19 + 31) & 255);
            px[k * 4 + 2] = (uint8_t)((220 - t * 37 + k * 7) & 255);
            px[k * 4 + 3] = 200;
        }
        [texs[t] replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:px bytesPerRow:16];
    }
    id<MTLSamplerState> smps[2] = {
        make_sampler(dev, MTLSamplerMinMagFilterNearest),
        make_sampler(dev, MTLSamplerMinMagFilterLinear)
    };

    id<MTLTexture> rts[16];
    id<MTLBuffer> rbs[16];
    for (int s = 0; s < RING; s++) {
        rts[s] = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModePrivate,
                            MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        rbs[s] = [dev newBufferWithLength:RB_BYTES options:MTLResourceStorageModeShared];
        memset(rbs[s].contents, 0, RB_BYTES);
    }

    BenchArena arena;
    arena_init(&arena, (size_t)draws * 512u + 256u * 1024u);
    W1BuildCtx bctx;
    memset(&bctx, 0, sizeof(bctx));
    bctx.arena = &arena; bctx.W = W; bctx.H = H; bctx.rb_bytes = RB_BYTES;
    bctx.draws = draws; bctx.working_set = working_set;
    bctx.vbuf_h = DECK_MTL4_OBJ_HANDLE(vbuf);
    for (int i = 0; i < 16; i++) bctx.pso_h[i] = DECK_MTL4_OBJ_HANDLE(psos[i]);
    bctx.xbuf_h = xbuf_h; bctx.tbuf_h = tbuf_h;
    for (int t = 0; t < 4; t++) bctx.tex_h[t] = DECK_MTL4_OBJ_HANDLE(texs[t]);
    for (int s = 0; s < 2; s++) bctx.smp_h[s] = DECK_MTL4_OBJ_HANDLE(smps[s]);
    for (int s = 0; s < RING; s++) {
        bctx.rt_h[s] = DECK_MTL4_OBJ_HANDLE(rts[s]);
        bctx.rb_h[s] = DECK_MTL4_OBJ_HANDLE(rbs[s]);
    }

    /* Precompute exact M3 reference checksums for the 16 phase patterns */
    uint64_t ref_cksums[16] = {0};
    for (int phase = 0; phase < 16; phase++) @autoreleasepool {
        struct WMTRenderPassInfo rpi;
        DeckMTL4WmtSegment segs[2];
        build_w1_frame(&bctx, phase, 0, &rpi, segs);
        id<MTLCommandBuffer> cb = [qRef commandBuffer];
        encode_wmt_segments_m3(cb, segs, 2);
        [cb commit];
        [cb waitUntilCompleted];
        assert(cb.status == MTLCommandBufferStatusCompleted);
        ref_cksums[phase] = fnv1a_64(rbs[0].contents, RB_BYTES);
        assert(ref_cksums[phase] != 0);
        memset(rbs[0].contents, 0, RB_BYTES);
    }
    if (cold_ref) {
        DECK_MTL4_LOCAL_RELEASE(qRef);
        qRef = nil;
    }

    /* Setup residency set & timed queue (both q3 and q4 equally cold when cold_ref=1) */
    id<MTLResidencySet> rset = nil;
    DeckMTL4Queue *q4 = NULL;
    if (is_m3) {
        if (cold_ref) q3 = [dev newCommandQueue];
    } else {
        if (!auto_res) {
            MTLResidencySetDescriptor *rsd = [[MTLResidencySetDescriptor alloc] init];
            rsd.initialCapacity = (NSUInteger)(working_set * 2 + 64);
            NSError *rerr = nil;
            rset = [dev newResidencySetWithDescriptor:rsd error:&rerr];
            DECK_MTL4_LOCAL_RELEASE(rsd);
            assert(rset && !rerr);
            [rset addAllocation:vbuf];
            for (int i = 0; i < working_set; i++) {
                [rset addAllocation:(id<MTLAllocation>)DECK_MTL4_BORROW(xbufs[i])];
                [rset addAllocation:(id<MTLAllocation>)DECK_MTL4_BORROW(tbufs[i])];
            }
            for (int t = 0; t < 4; t++) [rset addAllocation:texs[t]];
            for (int s = 0; s < RING; s++) {
                [rset addAllocation:rts[s]];
                [rset addAllocation:rbs[s]];
            }
            [rset commit];
            [rset requestResidency];
        }
        q4 = deck_mtl4_queue_create(dev, rset, 16, 0);
        assert(q4 != NULL);
    }

    id<MTLSharedEvent> ev = [dev newSharedEvent];
    assert(ev != nil);
    double *series = (double *)calloc((size_t)frames, sizeof(double));
    uint64_t slot_serial[16] = {0};
    int slot_phase[16];
    for (int s = 0; s < RING; s++) slot_phase[s] = -1;

    int bad_frames = 0, gpu_errors = 0, stalled_frames = 0, over100 = 0, near4s = 0;
    uint64_t cpu_encode_ns = 0;
    uint64_t m3_gpu_ns = 0;
    id<MTLCommandBuffer> slot_cb[16] = {0};

    const uint64_t init_end_ns = deck_mtl4_now_ns();
    const uint64_t loop_start_ns = init_end_ns;
    int completed = 0;
    uint32_t m4_flags = (auto_res ? DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY : 0u);

    for (int f = 0; f < frames; f++) @autoreleasepool {
        int slot = f % depth;
        const uint64_t t0 = deck_mtl4_now_ns();
        /* Reclaim slot if still in flight & verify prior frame's readback */
        if (slot_serial[slot] > 0) {
            if (![ev waitUntilSignaledValue:slot_serial[slot] timeoutMS:10000]) {
                gpu_errors++;
                break;
            }
            if (is_m3 && slot_cb[slot]) {
                [slot_cb[slot] waitUntilCompleted];
                if (slot_cb[slot].status != MTLCommandBufferStatusCompleted) gpu_errors++;
                else if (slot_cb[slot].GPUEndTime > slot_cb[slot].GPUStartTime)
                    m3_gpu_ns += (uint64_t)((slot_cb[slot].GPUEndTime - slot_cb[slot].GPUStartTime) * 1e9);
                DECK_MTL4_LOCAL_RELEASE(slot_cb[slot]);
                slot_cb[slot] = nil;
            }
            uint64_t got = fnv1a_64(rbs[slot].contents, RB_BYTES);
            if (got != ref_cksums[slot_phase[slot]]) bad_frames++;
        }

        struct WMTRenderPassInfo rpi;
        DeckMTL4WmtSegment segs[2];
        build_w1_frame(&bctx, f, slot, &rpi, segs);
        uint64_t sig = (uint64_t)(f + 1);

        if (is_m3) {
            uint64_t te0 = deck_mtl4_now_ns();
            id<MTLCommandBuffer> cb = [q3 commandBuffer];
            encode_wmt_segments_m3(cb, segs, 2);
            [cb encodeSignalEvent:ev value:sig];
            [cb commit];
            cpu_encode_ns += (deck_mtl4_now_ns() - te0);
#if !DECK_MTL4_ARC
            [cb retain];
#endif
            slot_cb[slot] = cb;
        } else {
            uint64_t te0 = deck_mtl4_now_ns();
            int ok = submit_wmt_m4(q4, segs, 2, m4_flags, split_mode, nil, 0, ev, sig);
            cpu_encode_ns += (deck_mtl4_now_ns() - te0);
            if (!ok) {
                gpu_errors++;
                break;
            }
        }
        slot_serial[slot] = sig;
        slot_phase[slot] = f & 15;

        if (depth == 1) {
            if (![ev waitUntilSignaledValue:sig timeoutMS:10000]) {
                gpu_errors++;
                break;
            }
            if (is_m3 && slot_cb[slot]) {
                [slot_cb[slot] waitUntilCompleted];
                if (slot_cb[slot].status != MTLCommandBufferStatusCompleted) gpu_errors++;
                else if (slot_cb[slot].GPUEndTime > slot_cb[slot].GPUStartTime)
                    m3_gpu_ns += (uint64_t)((slot_cb[slot].GPUEndTime - slot_cb[slot].GPUStartTime) * 1e9);
                DECK_MTL4_LOCAL_RELEASE(slot_cb[slot]);
                slot_cb[slot] = nil;
            }
            uint64_t got = fnv1a_64(rbs[slot].contents, RB_BYTES);
            if (got != ref_cksums[slot_phase[slot]]) bad_frames++;
            slot_serial[slot] = 0;
        }

        double ms = (double)(deck_mtl4_now_ns() - t0) / 1e6;
        series[f] = ms;
        if (ms > 100.0) over100++;
        if (ms >= 2000.0) stalled_frames++;
        if (ms >= 3500.0) near4s++;
        completed++;
    }

    const uint64_t loop_end_ns = deck_mtl4_now_ns();
    /* Final drain & verify remaining in-flight slots */
    for (int s = 0; s < depth; s++) {
        if (slot_serial[s] > 0) {
            if (![ev waitUntilSignaledValue:slot_serial[s] timeoutMS:10000]) {
                gpu_errors++;
            } else {
                if (is_m3 && slot_cb[s]) {
                    [slot_cb[s] waitUntilCompleted];
                    if (slot_cb[s].status != MTLCommandBufferStatusCompleted) gpu_errors++;
                    else if (slot_cb[s].GPUEndTime > slot_cb[s].GPUStartTime)
                        m3_gpu_ns += (uint64_t)((slot_cb[s].GPUEndTime - slot_cb[s].GPUStartTime) * 1e9);
                }
                uint64_t got = fnv1a_64(rbs[s].contents, RB_BYTES);
                if (got != ref_cksums[slot_phase[s]]) bad_frames++;
            }
            if (slot_cb[s]) { DECK_MTL4_LOCAL_RELEASE(slot_cb[s]); slot_cb[s] = nil; }
            slot_serial[s] = 0;
        }
    }

    DeckMTL4Stats st; memset(&st, 0, sizeof(st));
    DeckMTL4FeedbackQuery fb; memset(&fb, 0, sizeof(fb));
    if (q4) {
        if (!deck_mtl4_queue_drain_feedback(q4, 10000, 2000)) gpu_errors++;
        deck_mtl4_queue_get_stats(q4, &st);
        deck_mtl4_queue_get_feedback(q4, &fb);
    }
    const uint64_t drain_end_ns = deck_mtl4_now_ns();

    BenchReport rep;
    memset(&rep, 0, sizeof(rep));
    rep.workload = "w1";
    rep.variant = variant;
    rep.schedule = auto_res ? "auto_res" : "ext_rset";
    rep.target = frames;
    rep.completed = completed;
    rep.depth = depth;
    rep.draws = draws;
    rep.validate = validate;
    rep.bad_frames = bad_frames;
    rep.gpu_errors = gpu_errors + (int)fb.batches_gpu_errors;
    rep.faulted = (int)fb.faulted;
    rep.m4_done = fb.batches_completed;
    rep.m4_timed = fb.batches_gpu_timed;
    rep.m4_untimed = fb.batches_completed >= fb.batches_gpu_timed ? (fb.batches_completed - fb.batches_gpu_timed) : 0;
    rep.raw_fb_stalls = fb.batches_silent_stalls;
    rep.stalled_frames = stalled_frames;
    rep.over100 = over100;
    rep.near4s = near4s;
    rep.frame0_ms = completed > 0 ? series[0] : 0.0;
    rep.init_ms = (double)(init_end_ns - proc_start_ns) / 1e6;
    rep.loop_ms = (double)(loop_end_ns - loop_start_ns) / 1e6;
    rep.drain_ms = (double)(drain_end_ns - loop_end_ns) / 1e6;
    rep.wall_ms = (double)(drain_end_ns - proc_start_ns) / 1e6;
    rep.cpu_encode_sum_ms = (double)cpu_encode_ns / 1e6;
    rep.gpu_sum_ms = is_m3 ? ((double)m3_gpu_ns / 1e6) : ((double)fb.total_gpu_ns / 1e6);
    rep.alloc_waits = st.allocator_waits;
    rep.alloc_resets = st.allocator_resets;
    rep.candidates = (uint64_t)completed;
    rep.m4_admitted = is_m3 ? 0 : st.batches_submitted;
    rep.m3_replayed = is_m3 ? (uint64_t)completed : 0;
    rep.intra_barriers = st.intra_encoder_barriers;
    rep.queue_barriers = st.queue_barriers;
    rep.unique_bufs = working_set * 2;
    rep.work_score = draws + 1;
    rep.cold_ref = cold_ref;

    emit_report(&rep, series, completed, emit_series);

    free(series);
    arena_destroy(&arena);
    if (q4) deck_mtl4_queue_destroy(q4);
    if (rset) { [rset endResidency]; DECK_MTL4_LOCAL_RELEASE(rset); }
    DECK_MTL4_LOCAL_RELEASE(ev);
    for (int s = 0; s < RING; s++) { DECK_MTL4_LOCAL_RELEASE(rts[s]); DECK_MTL4_LOCAL_RELEASE(rbs[s]); }
    for (int t = 0; t < 4; t++) DECK_MTL4_LOCAL_RELEASE(texs[t]);
    for (int s = 0; s < 2; s++) DECK_MTL4_LOCAL_RELEASE(smps[s]);
    for (int i = 0; i < working_set; i++) { DECK_MTL4_RELEASE_PTR(xbufs[i]); DECK_MTL4_RELEASE_PTR(tbufs[i]); }
    free(xbufs); free(tbufs); free(xbuf_h); free(tbuf_h);
    DECK_MTL4_LOCAL_RELEASE(vbuf);
    for (int i = 0; i < 16; i++) DECK_MTL4_LOCAL_RELEASE(psos[i]);
    if (q3) DECK_MTL4_LOCAL_RELEASE(q3);

    return (completed != frames || rep.bad_frames || rep.gpu_errors || rep.faulted) ? 1 : 0;
}

/* =========================================================================
 * W2 & W4: Coalesced Render+Compute+Blit Chain (and W4 Sustained Wraparound)
 * ========================================================================= */
typedef struct W2BuildCtx {
    BenchArena *arena;
    struct WMTRenderPassInfo *rpis;
    DeckMTL4WmtSegment *segs;
    NSUInteger W, H;
    size_t rb_bytes;
    int rounds;
    int draws_per_round;
    uint64_t rpso_h, cs1_h, cs2_h, smp_h, vbuf_h, xbuf_h, tbuf_h, seed_h;
    uint64_t rtA_h[16], mid1_h[16], mid2_h[16], rtP_h[16], rb_h[16];
} W2BuildCtx;

static uint32_t build_w2_frame(const W2BuildCtx *ctx, int fidx, int slot) {
    BenchArena *arena = ctx->arena;
    struct WMTRenderPassInfo *rpis = ctx->rpis;
    DeckMTL4WmtSegment *segs = ctx->segs;
    const int ndr = ctx->draws_per_round > 0 ? ctx->draws_per_round : 1;
    arena_reset(arena);
    int phase = fidx & 15;
    uint32_t nseg = 0;
    for (int k = 0; k < ctx->rounds; k++) {
        uint64_t inTex_h = (k == 0) ? ctx->seed_h : ctx->rtP_h[slot];
        memset(&rpis[k], 0, sizeof(rpis[k]));
        rpis[k].colors[0].texture = ctx->rtA_h[slot];
        rpis[k].colors[0].load_action = WMTLoadActionDontCare;
        rpis[k].colors[0].store_action = WMTStoreActionStore;

        WmtChain rch = {NULL, NULL};
        struct wmtcmd_render_setviewport *vp = arena_alloc(arena, sizeof(*vp));
        vp->type = WMTRenderCommandSetViewport;
        vp->viewport.width = (double)ctx->W; vp->viewport.height = (double)ctx->H; vp->viewport.zfar = 1.0;
        wmt_chain_push(&rch, vp);
        struct wmtcmd_render_setpso *sp = arena_alloc(arena, sizeof(*sp));
        sp->type = WMTRenderCommandSetPSO; sp->pso = ctx->rpso_h;
        wmt_chain_push(&rch, sp);
        struct wmtcmd_render_setbuffer *vb = arena_alloc(arena, sizeof(*vb));
        vb->type = WMTRenderCommandSetVertexBuffer; vb->index = 0; vb->buffer = ctx->vbuf_h;
        wmt_chain_push(&rch, vb);
        struct wmtcmd_render_setbuffer *xb = arena_alloc(arena, sizeof(*xb));
        xb->type = WMTRenderCommandSetVertexBuffer; xb->index = 1; xb->buffer = ctx->xbuf_h;
        wmt_chain_push(&rch, xb);
        struct wmtcmd_render_setbuffer *tb = arena_alloc(arena, sizeof(*tb));
        tb->type = WMTRenderCommandSetFragmentBuffer; tb->index = 0; tb->buffer = ctx->tbuf_h;
        wmt_chain_push(&rch, tb);
        struct wmtcmd_render_settexture *tx = arena_alloc(arena, sizeof(*tx));
        tx->type = WMTRenderCommandSetFragmentTexture; tx->index = 0; tx->texture = inTex_h;
        wmt_chain_push(&rch, tx);
        struct wmtcmd_render_setsamplerstate *sm = arena_alloc(arena, sizeof(*sm));
        sm->type = WMTRenderCommandSetFragmentSamplerState; sm->index = 0; sm->sampler = ctx->smp_h;
        wmt_chain_push(&rch, sm);
        for (int dr_i = 0; dr_i < ndr; dr_i++) {
            float *dyn = arena_alloc(arena, 16);
            dyn[0] = 0.88f + 0.006f * (float)phase - 0.002f * (float)(dr_i & 7);
            dyn[1] = 0.94f - 0.001f * (float)(dr_i & 3);
            dyn[2] = 0.90f - 0.004f * (float)(k & 15);
            dyn[3] = 1.0f;
            struct wmtcmd_render_setbytes *sb = arena_alloc(arena, sizeof(*sb));
            sb->type = WMTRenderCommandSetFragmentBytes; sb->index = 1; sb->length = 16; sb->bytes.ptr = dyn;
            wmt_chain_push(&rch, sb);
            struct wmtcmd_render_draw *dr = arena_alloc(arena, sizeof(*dr));
            dr->type = WMTRenderCommandDraw; dr->primitive_type = WMTPrimitiveTypeTriangle;
            dr->vertex_count = 6; dr->instance_count = 1;
            wmt_chain_push(&rch, dr);
        }

        segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_RENDER, .flags = 0,
            .render_pass_ptr = (uint64_t)(uintptr_t)&rpis[k], .cmd_head_ptr = (uint64_t)(uintptr_t)rch.head };

        /* Compute 1: rtA -> mid1 */
        WmtChain c1 = {NULL, NULL};
        struct wmtcmd_compute_setpso *cp1 = arena_alloc(arena, sizeof(*cp1));
        cp1->type = WMTComputeCommandSetPSO; cp1->pso = ctx->cs1_h;
        cp1->threadgroup_size = (struct WMTSize){8, 8, 1};
        wmt_chain_push(&c1, cp1);
        struct wmtcmd_compute_settexture *c1t0 = arena_alloc(arena, sizeof(*c1t0));
        c1t0->type = WMTComputeCommandSetTexture; c1t0->index = 0; c1t0->texture = ctx->rtA_h[slot];
        wmt_chain_push(&c1, c1t0);
        struct wmtcmd_compute_settexture *c1t1 = arena_alloc(arena, sizeof(*c1t1));
        c1t1->type = WMTComputeCommandSetTexture; c1t1->index = 1; c1t1->texture = ctx->mid1_h[slot];
        wmt_chain_push(&c1, c1t1);
        float *p1 = arena_alloc(arena, 16);
        p1[0] = 0.78f; p1[1] = 0.84f; p1[2] = 0.72f; p1[3] = 0.04f + 0.003f * (float)phase;
        struct wmtcmd_compute_setbytes *c1b = arena_alloc(arena, sizeof(*c1b));
        c1b->type = WMTComputeCommandSetBytes; c1b->index = 0; c1b->length = 16; c1b->bytes.ptr = p1;
        wmt_chain_push(&c1, c1b);
        struct wmtcmd_compute_dispatch *d1 = arena_alloc(arena, sizeof(*d1));
        d1->type = WMTComputeCommandDispatch; d1->size = (struct WMTSize){ctx->W / 8, ctx->H / 8, 1};
        wmt_chain_push(&c1, d1);
        segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_COMPUTE, .flags = 0,
            .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)c1.head };

        /* Compute 2 (barrier flag=1 because it reads mid1 written by Compute 1) */
        WmtChain c2 = {NULL, NULL};
        struct wmtcmd_compute_setpso *cp2 = arena_alloc(arena, sizeof(*cp2));
        cp2->type = WMTComputeCommandSetPSO; cp2->pso = ctx->cs2_h;
        cp2->threadgroup_size = (struct WMTSize){8, 8, 1};
        wmt_chain_push(&c2, cp2);
        struct wmtcmd_compute_settexture *c2t0 = arena_alloc(arena, sizeof(*c2t0));
        c2t0->type = WMTComputeCommandSetTexture; c2t0->index = 0; c2t0->texture = ctx->mid1_h[slot];
        wmt_chain_push(&c2, c2t0);
        struct wmtcmd_compute_settexture *c2t1 = arena_alloc(arena, sizeof(*c2t1));
        c2t1->type = WMTComputeCommandSetTexture; c2t1->index = 1; c2t1->texture = ctx->mid2_h[slot];
        wmt_chain_push(&c2, c2t1);
        float *p2 = arena_alloc(arena, 16);
        p2[0] = 0.60f; p2[1] = 0.40f; p2[2] = 0.02f; p2[3] = 0.03f;
        struct wmtcmd_compute_setbytes *c2b = arena_alloc(arena, sizeof(*c2b));
        c2b->type = WMTComputeCommandSetBytes; c2b->index = 0; c2b->length = 16; c2b->bytes.ptr = p2;
        wmt_chain_push(&c2, c2b);
        struct wmtcmd_compute_dispatch *d2 = arena_alloc(arena, sizeof(*d2));
        d2->type = WMTComputeCommandDispatch; d2->size = (struct WMTSize){ctx->W / 8, ctx->H / 8, 1};
        wmt_chain_push(&c2, d2);
        segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_COMPUTE, .flags = 1u,
            .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)c2.head };

        /* Blit copy: mid2 -> rtP */
        WmtChain bl = {NULL, NULL};
        struct wmtcmd_blit_copy_from_texture_to_texture *tt = arena_alloc(arena, sizeof(*tt));
        tt->type = WMTBlitCommandCopyFromTextureToTexture;
        tt->src = ctx->mid2_h[slot]; tt->src_size = (struct WMTSize){ctx->W, ctx->H, 1};
        tt->dst = ctx->rtP_h[slot];
        wmt_chain_push(&bl, tt);
        segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_BLIT, .flags = 0,
            .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)bl.head };
    }
    /* Final readback: rtP -> rbs[slot] */
    WmtChain rb = {NULL, NULL};
    struct wmtcmd_blit_copy_from_texture_to_buffer *tb = arena_alloc(arena, sizeof(*tb));
    tb->type = WMTBlitCommandCopyFromTextureToBuffer;
    tb->src = ctx->rtP_h[slot]; tb->size = (struct WMTSize){ctx->W, ctx->H, 1};
    tb->dst = ctx->rb_h[slot];
    tb->bytes_per_row = (uint32_t)(ctx->W * 4); tb->bytes_per_image = (uint32_t)ctx->rb_bytes;
    wmt_chain_push(&rb, tb);
    segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_BLIT, .flags = 0,
        .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)rb.head };
    return nseg;
}

static int run_w2_or_w4(id<MTLDevice> dev, id<MTLLibrary> lib, const char *workload,
                        const char *variant, int frames, int depth, int rounds,
                        int round_robin, int cold_ref, int validate, int emit_series, uint64_t proc_start_ns) {
    const int is_m3 = !strcmp(variant, "m3");
    const int split_mode = !strcmp(variant, "m4_split");
    assert(is_m3 || !strcmp(variant, "m4_op58") || split_mode);
    const NSUInteger W = 128, H = 128;
    const size_t RB_BYTES = W * H * 4;
    const int RING = 16;
    if (depth < 1) depth = 1;
    if (depth > RING) depth = RING;

    const MTLTextureUsage usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLCommandQueue> qRef = [dev newCommandQueue];
    id<MTLCommandQueue> q3 = cold_ref ? nil : qRef;
    id<MTLRenderPipelineState> rpso = make_rpso(dev, lib, NO, MTLBlendOperationAdd,
                                                MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll);
    id<MTLComputePipelineState> cs1 = make_cpso(dev, lib, @"cs_step1");
    id<MTLComputePipelineState> cs2 = make_cpso(dev, lib, @"cs_step2");
    id<MTLSamplerState> smp = make_sampler(dev, MTLSamplerMinMagFilterLinear);

    BenchVert quad[6] = { {-1,-1, 0,0}, {1,-1, 1,0}, {1,1, 1,1}, {-1,-1, 0,0}, {1,1, 1,1}, {-1,1, 0,1} };
    float xf[4] = {0, 0, 1, 1};
    float ti[4] = {0.98f, 0.99f, 0.97f, 1.0f};
    id<MTLBuffer> vbuf = [dev newBufferWithBytes:quad length:sizeof(quad) options:MTLResourceStorageModeShared];
    id<MTLBuffer> xbuf = [dev newBufferWithBytes:xf length:16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> tbuf = [dev newBufferWithBytes:ti length:16 options:MTLResourceStorageModeShared];

    id<MTLTexture> seed = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModeShared, MTLTextureUsageShaderRead);
    uint8_t *px = (uint8_t *)malloc(RB_BYTES);
    for (NSUInteger i = 0; i < W * H; i++) {
        px[i * 4 + 0] = (uint8_t)((i * 3 + 11) & 255);
        px[i * 4 + 1] = (uint8_t)(((i / W) * 5 + 23) & 255);
        px[i * 4 + 2] = (uint8_t)((((i % W) ^ (i / W)) * 7) & 255);
        px[i * 4 + 3] = 255;
    }
    [seed replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:px bytesPerRow:W * 4];
    free(px);

    id<MTLTexture> rtA[16], mid1[16], mid2[16], rtP[16];
    id<MTLBuffer> rbs[16];
    for (int s = 0; s < RING; s++) {
        rtA[s]  = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModePrivate, usage);
        mid1[s] = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModePrivate, usage);
        mid2[s] = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModePrivate, usage);
        rtP[s]  = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModePrivate, usage);
        rbs[s]  = [dev newBufferWithLength:RB_BYTES options:MTLResourceStorageModeShared];
        memset(rbs[s].contents, 0, RB_BYTES);
    }

    BenchArena arena;
    arena_init(&arena, (size_t)rounds * 4096u + 64u * 1024u);
    const uint32_t max_segs = (uint32_t)(rounds * 4 + 1);
    struct WMTRenderPassInfo *rpis = (struct WMTRenderPassInfo *)calloc((size_t)rounds, sizeof(*rpis));
    DeckMTL4WmtSegment *segs = (DeckMTL4WmtSegment *)calloc(max_segs, sizeof(*segs));

    W2BuildCtx w2ctx;
    memset(&w2ctx, 0, sizeof(w2ctx));
    w2ctx.arena = &arena; w2ctx.rpis = rpis; w2ctx.segs = segs;
    w2ctx.W = W; w2ctx.H = H; w2ctx.rb_bytes = RB_BYTES; w2ctx.rounds = rounds;
    w2ctx.rpso_h = DECK_MTL4_OBJ_HANDLE(rpso); w2ctx.cs1_h = DECK_MTL4_OBJ_HANDLE(cs1);
    w2ctx.cs2_h = DECK_MTL4_OBJ_HANDLE(cs2); w2ctx.smp_h = DECK_MTL4_OBJ_HANDLE(smp);
    w2ctx.vbuf_h = DECK_MTL4_OBJ_HANDLE(vbuf); w2ctx.xbuf_h = DECK_MTL4_OBJ_HANDLE(xbuf);
    w2ctx.tbuf_h = DECK_MTL4_OBJ_HANDLE(tbuf); w2ctx.seed_h = DECK_MTL4_OBJ_HANDLE(seed);
    for (int s = 0; s < RING; s++) {
        w2ctx.rtA_h[s] = DECK_MTL4_OBJ_HANDLE(rtA[s]);
        w2ctx.mid1_h[s] = DECK_MTL4_OBJ_HANDLE(mid1[s]);
        w2ctx.mid2_h[s] = DECK_MTL4_OBJ_HANDLE(mid2[s]);
        w2ctx.rtP_h[s] = DECK_MTL4_OBJ_HANDLE(rtP[s]);
        w2ctx.rb_h[s] = DECK_MTL4_OBJ_HANDLE(rbs[s]);
    }

    uint64_t ref_cksums[16] = {0};
    for (int phase = 0; phase < 16; phase++) @autoreleasepool {
        uint32_t nseg = build_w2_frame(&w2ctx, phase, 0);
        id<MTLCommandBuffer> cb = [qRef commandBuffer];
        encode_wmt_segments_m3(cb, segs, nseg);
        [cb commit];
        [cb waitUntilCompleted];
        assert(cb.status == MTLCommandBufferStatusCompleted);
        ref_cksums[phase] = fnv1a_64(rbs[0].contents, RB_BYTES);
        assert(ref_cksums[phase] != 0);
        memset(rbs[0].contents, 0, RB_BYTES);
    }
    if (cold_ref) {
        DECK_MTL4_LOCAL_RELEASE(qRef);
        qRef = nil;
    }

    id<MTLResidencySet> rset = nil;
    DeckMTL4Queue *q4 = NULL;
    if (is_m3) {
        if (cold_ref) q3 = [dev newCommandQueue];
    } else {
        MTLResidencySetDescriptor *rsd = [[MTLResidencySetDescriptor alloc] init];
        rsd.initialCapacity = 128;
        NSError *rerr = nil;
        rset = [dev newResidencySetWithDescriptor:rsd error:&rerr];
        DECK_MTL4_LOCAL_RELEASE(rsd);
        assert(rset && !rerr);
        [rset addAllocation:vbuf]; [rset addAllocation:xbuf]; [rset addAllocation:tbuf]; [rset addAllocation:seed];
        for (int s = 0; s < RING; s++) {
            [rset addAllocation:rtA[s]]; [rset addAllocation:mid1[s]];
            [rset addAllocation:mid2[s]]; [rset addAllocation:rtP[s]]; [rset addAllocation:rbs[s]];
        }
        [rset commit]; [rset requestResidency];
        q4 = deck_mtl4_queue_create(dev, rset, 16, 0);
        assert(q4 != NULL);
    }

    id<MTLSharedEvent> ev = [dev newSharedEvent];
    double *series = (double *)calloc((size_t)frames, sizeof(double));
    uint64_t slot_serial[16] = {0};
    int slot_phase[16];
    id<MTLCommandBuffer> slot_cb[16] = {0};
    for (int s = 0; s < RING; s++) slot_phase[s] = -1;

    int bad_frames = 0, gpu_errors = 0, stalled_frames = 0, over100 = 0, near4s = 0;
    uint64_t cpu_encode_ns = 0, m3_gpu_ns = 0;
    const uint64_t init_end_ns = deck_mtl4_now_ns();
    const uint64_t loop_start_ns = init_end_ns;
    int completed = 0;
    uint32_t m4_flags = round_robin ? DECK_MTL4_BATCH_FLAG_ROUND_ROBIN : 0u;

    for (int f = 0; f < frames; f++) @autoreleasepool {
        int slot = f % depth;
        const uint64_t t0 = deck_mtl4_now_ns();
        if (slot_serial[slot] > 0) {
            if (![ev waitUntilSignaledValue:slot_serial[slot] timeoutMS:10000]) { gpu_errors++; break; }
            if (is_m3 && slot_cb[slot]) {
                [slot_cb[slot] waitUntilCompleted];
                if (slot_cb[slot].status != MTLCommandBufferStatusCompleted) gpu_errors++;
                else if (slot_cb[slot].GPUEndTime > slot_cb[slot].GPUStartTime)
                    m3_gpu_ns += (uint64_t)((slot_cb[slot].GPUEndTime - slot_cb[slot].GPUStartTime) * 1e9);
                DECK_MTL4_LOCAL_RELEASE(slot_cb[slot]);
                slot_cb[slot] = nil;
            }
            if (fnv1a_64(rbs[slot].contents, RB_BYTES) != ref_cksums[slot_phase[slot]]) bad_frames++;
        }

        uint32_t nseg = build_w2_frame(&w2ctx, f, slot);
        uint64_t sig = (uint64_t)(f + 1);
        if (is_m3) {
            uint64_t te0 = deck_mtl4_now_ns();
            id<MTLCommandBuffer> cb = [q3 commandBuffer];
            encode_wmt_segments_m3(cb, segs, nseg);
            [cb encodeSignalEvent:ev value:sig];
            [cb commit];
            cpu_encode_ns += (deck_mtl4_now_ns() - te0);
#if !DECK_MTL4_ARC
            [cb retain];
#endif
            slot_cb[slot] = cb;
        } else {
            uint64_t te0 = deck_mtl4_now_ns();
            int ok = submit_wmt_m4(q4, segs, nseg, m4_flags, split_mode, nil, 0, ev, sig);
            cpu_encode_ns += (deck_mtl4_now_ns() - te0);
            if (!ok) { gpu_errors++; break; }
        }
        slot_serial[slot] = sig;
        slot_phase[slot] = f & 15;

        if (depth == 1) {
            if (![ev waitUntilSignaledValue:sig timeoutMS:10000]) { gpu_errors++; break; }
            if (is_m3 && slot_cb[slot]) {
                [slot_cb[slot] waitUntilCompleted];
                if (slot_cb[slot].status != MTLCommandBufferStatusCompleted) gpu_errors++;
                else if (slot_cb[slot].GPUEndTime > slot_cb[slot].GPUStartTime)
                    m3_gpu_ns += (uint64_t)((slot_cb[slot].GPUEndTime - slot_cb[slot].GPUStartTime) * 1e9);
                DECK_MTL4_LOCAL_RELEASE(slot_cb[slot]);
                slot_cb[slot] = nil;
            }
            if (fnv1a_64(rbs[slot].contents, RB_BYTES) != ref_cksums[slot_phase[slot]]) bad_frames++;
            slot_serial[slot] = 0;
        }
        double ms = (double)(deck_mtl4_now_ns() - t0) / 1e6;
        series[f] = ms;
        if (ms > 100.0) over100++;
        if (ms >= 2000.0) stalled_frames++;
        if (ms >= 3500.0) near4s++;
        completed++;
    }

    const uint64_t loop_end_ns = deck_mtl4_now_ns();
    for (int s = 0; s < depth; s++) {
        if (slot_serial[s] > 0) {
            if (![ev waitUntilSignaledValue:slot_serial[s] timeoutMS:10000]) gpu_errors++;
            else {
                if (is_m3 && slot_cb[s]) {
                    [slot_cb[s] waitUntilCompleted];
                    if (slot_cb[s].status != MTLCommandBufferStatusCompleted) gpu_errors++;
                    else if (slot_cb[s].GPUEndTime > slot_cb[s].GPUStartTime)
                        m3_gpu_ns += (uint64_t)((slot_cb[s].GPUEndTime - slot_cb[s].GPUStartTime) * 1e9);
                }
                if (fnv1a_64(rbs[s].contents, RB_BYTES) != ref_cksums[slot_phase[s]]) bad_frames++;
            }
            if (slot_cb[s]) { DECK_MTL4_LOCAL_RELEASE(slot_cb[s]); slot_cb[s] = nil; }
            slot_serial[s] = 0;
        }
    }

    DeckMTL4Stats st; memset(&st, 0, sizeof(st));
    DeckMTL4FeedbackQuery fb; memset(&fb, 0, sizeof(fb));
    if (q4) {
        if (!deck_mtl4_queue_drain_feedback(q4, 10000, 2000)) gpu_errors++;
        deck_mtl4_queue_get_stats(q4, &st);
        deck_mtl4_queue_get_feedback(q4, &fb);
    }
    const uint64_t drain_end_ns = deck_mtl4_now_ns();

    BenchReport rep;
    memset(&rep, 0, sizeof(rep));
    rep.workload = workload;
    rep.variant = variant;
    rep.schedule = round_robin ? "round_robin" : "natural";
    rep.target = frames;
    rep.completed = completed;
    rep.depth = depth;
    rep.draws = rounds;
    rep.validate = validate;
    rep.bad_frames = bad_frames;
    rep.gpu_errors = gpu_errors + (int)fb.batches_gpu_errors;
    rep.faulted = (int)fb.faulted;
    rep.m4_done = fb.batches_completed;
    rep.m4_timed = fb.batches_gpu_timed;
    rep.m4_untimed = fb.batches_completed >= fb.batches_gpu_timed ? (fb.batches_completed - fb.batches_gpu_timed) : 0;
    rep.raw_fb_stalls = fb.batches_silent_stalls;
    rep.stalled_frames = stalled_frames;
    rep.over100 = over100;
    rep.near4s = near4s;
    rep.frame0_ms = completed > 0 ? series[0] : 0.0;
    rep.init_ms = (double)(init_end_ns - proc_start_ns) / 1e6;
    rep.loop_ms = (double)(loop_end_ns - loop_start_ns) / 1e6;
    rep.drain_ms = (double)(drain_end_ns - loop_end_ns) / 1e6;
    rep.wall_ms = (double)(drain_end_ns - proc_start_ns) / 1e6;
    rep.cpu_encode_sum_ms = (double)cpu_encode_ns / 1e6;
    rep.gpu_sum_ms = is_m3 ? ((double)m3_gpu_ns / 1e6) : ((double)fb.total_gpu_ns / 1e6);
    rep.alloc_waits = st.allocator_waits;
    rep.alloc_resets = st.allocator_resets;
    rep.candidates = (uint64_t)completed;
    rep.m4_admitted = is_m3 ? 0 : st.batches_submitted;
    rep.m3_replayed = is_m3 ? (uint64_t)completed : 0;
    rep.intra_barriers = st.intra_encoder_barriers;
    rep.queue_barriers = st.queue_barriers;
    rep.unique_bufs = 0;
    rep.work_score = rounds * 7 + 1;
    rep.cold_ref = cold_ref;

    emit_report(&rep, series, completed, emit_series);

    free(series); free(rpis); free(segs); arena_destroy(&arena);
    if (q4) deck_mtl4_queue_destroy(q4);
    if (rset) { [rset endResidency]; DECK_MTL4_LOCAL_RELEASE(rset); }
    DECK_MTL4_LOCAL_RELEASE(ev);
    for (int s = 0; s < RING; s++) {
        DECK_MTL4_LOCAL_RELEASE(rtA[s]); DECK_MTL4_LOCAL_RELEASE(mid1[s]);
        DECK_MTL4_LOCAL_RELEASE(mid2[s]); DECK_MTL4_LOCAL_RELEASE(rtP[s]);
        DECK_MTL4_LOCAL_RELEASE(rbs[s]);
    }
    DECK_MTL4_LOCAL_RELEASE(seed); DECK_MTL4_LOCAL_RELEASE(vbuf);
    DECK_MTL4_LOCAL_RELEASE(xbuf); DECK_MTL4_LOCAL_RELEASE(tbuf);
    DECK_MTL4_LOCAL_RELEASE(smp); DECK_MTL4_LOCAL_RELEASE(cs1);
    DECK_MTL4_LOCAL_RELEASE(cs2); DECK_MTL4_LOCAL_RELEASE(rpso);
    if (q3) DECK_MTL4_LOCAL_RELEASE(q3);

    return (completed != frames || rep.bad_frames || rep.gpu_errors || rep.faulted) ? 1 : 0;
}

/* =========================================================================
 * W3: Continuous M3 Recording Interleaving Matrix
 *     Compares direct_m3 vs g10_guard vs pega_gate across schedules:
 *       cpu_open       - bg M3 CB open while prior M3 finished on GPU (G10=0%)
 *       gpu_busy       - bg M3 submits heavy GPU work + keeps CB open (ready_only blocks!)
 *       gap16_inphase  - bg M3 closed+ready every 16th cycle (G10=6.25%)
 *       gap16_outphase - bg M3 closed/opened out-of-phase (G10=0%)
 *     Real M4->M3 data dependency: candidate writes sharedBuf, bg M3 reads
 *     sharedBuf -> bgReadback, verified EVERY cycle for stale reads!
 * ========================================================================= */
static int run_w3(id<MTLDevice> dev, id<MTLLibrary> lib, const char *variant,
                  const char *schedule, int frames, int work_rounds, int draws_per_round,
                  int pega_min_score, int validate, int emit_series, uint64_t proc_start_ns) {
    const int is_direct_m3 = !strcmp(variant, "direct_m3");
    const int is_g10_guard = !strcmp(variant, "g10_guard");
    const int is_pega_gate = !strcmp(variant, "pega_gate");
    assert(is_direct_m3 || is_g10_guard || is_pega_gate);
    if (draws_per_round < 1) draws_per_round = 1;
    if (pega_min_score < 0) pega_min_score = 0;
    /* Exact PE work-score formula (per M1-C spec: draw+=1, dispatch+=2, copy/fill+=1, barrier+=1). */
    const int work_score = (work_rounds > 0) ? (work_rounds * (draws_per_round + 6) + 1) : 1;

    const int sched_cpu_open   = !strcmp(schedule, "cpu_open");
    const int sched_gpu_busy   = !strcmp(schedule, "gpu_busy");
    const int sched_gap16_in   = !strcmp(schedule, "gap16_inphase");
    const int sched_gap16_out  = !strcmp(schedule, "gap16_outphase");
    assert(sched_cpu_open || sched_gpu_busy || sched_gap16_in || sched_gap16_out);

    const NSUInteger W = 128, H = 128;
    const size_t DATA_BYTES = work_rounds > 0 ? (W * H * 4) : 16384u;
    const uint32_t SPIN_ELEMS = 4096;
    const MTLTextureUsage usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;

    id<MTLCommandQueue> q3 = [dev newCommandQueue];
    id<MTLComputePipelineState> cSpin = make_cpso(dev, lib, @"cs_heavy_spin");
    id<MTLRenderPipelineState> rpso = work_rounds > 0
        ? make_rpso(dev, lib, NO, MTLBlendOperationAdd, MTLBlendFactorOne, MTLBlendFactorZero, MTLColorWriteMaskAll) : nil;
    id<MTLComputePipelineState> cs1 = work_rounds > 0 ? make_cpso(dev, lib, @"cs_step1") : nil;
    id<MTLComputePipelineState> cs2 = work_rounds > 0 ? make_cpso(dev, lib, @"cs_step2") : nil;
    id<MTLSamplerState> smp = work_rounds > 0 ? make_sampler(dev, MTLSamplerMinMagFilterLinear) : nil;

    id<MTLBuffer> sharedBuf = [dev newBufferWithLength:DATA_BYTES options:MTLResourceStorageModePrivate];
    id<MTLBuffer> bgReadback = [dev newBufferWithLength:DATA_BYTES options:MTLResourceStorageModeShared];
    id<MTLBuffer> spinBuf = [dev newBufferWithLength:SPIN_ELEMS * sizeof(uint32_t) options:MTLResourceStorageModePrivate];
    memset(bgReadback.contents, 0, DATA_BYTES);

    id<MTLBuffer> vbuf = nil, xbuf = nil, tbuf = nil;
    id<MTLTexture> seed = nil, rtA = nil, mid1 = nil, mid2 = nil, rtP = nil;
    BenchArena arena;
    arena_init(&arena, work_rounds > 0
        ? ((size_t)work_rounds * ((size_t)draws_per_round * 256u + 4096u) + 64u * 1024u)
        : 16384u);
    struct WMTRenderPassInfo *rpis = work_rounds > 0
        ? (struct WMTRenderPassInfo *)calloc((size_t)work_rounds, sizeof(*rpis)) : NULL;
    DeckMTL4WmtSegment *wsegs = (DeckMTL4WmtSegment *)calloc((size_t)(work_rounds * 4 + 2), sizeof(*wsegs));
    W2BuildCtx w2ctx;
    memset(&w2ctx, 0, sizeof(w2ctx));
    uint64_t ref_cksums[16] = {0};

    if (work_rounds > 0) {
        BenchVert quad[6] = { {-1,-1, 0,0}, {1,-1, 1,0}, {1,1, 1,1}, {-1,-1, 0,0}, {1,1, 1,1}, {-1,1, 0,1} };
        float xf[4] = {0, 0, 1, 1};
        float ti[4] = {0.98f, 0.99f, 0.97f, 1.0f};
        vbuf = [dev newBufferWithBytes:quad length:sizeof(quad) options:MTLResourceStorageModeShared];
        xbuf = [dev newBufferWithBytes:xf length:16 options:MTLResourceStorageModeShared];
        tbuf = [dev newBufferWithBytes:ti length:16 options:MTLResourceStorageModeShared];
        seed = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModeShared, MTLTextureUsageShaderRead);
        uint8_t *px = (uint8_t *)malloc(DATA_BYTES);
        for (NSUInteger i = 0; i < W * H; i++) {
            px[i * 4 + 0] = (uint8_t)((i * 3 + 11) & 255);
            px[i * 4 + 1] = (uint8_t)(((i / W) * 5 + 23) & 255);
            px[i * 4 + 2] = (uint8_t)((((i % W) ^ (i / W)) * 7) & 255);
            px[i * 4 + 3] = 255;
        }
        [seed replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:px bytesPerRow:W * 4];
        free(px);
        rtA  = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModePrivate, usage);
        mid1 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModePrivate, usage);
        mid2 = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModePrivate, usage);
        rtP  = make_tex2d(dev, W, H, MTLPixelFormatRGBA8Unorm, MTLStorageModePrivate, usage);

        w2ctx.arena = &arena; w2ctx.rpis = rpis; w2ctx.segs = wsegs;
        w2ctx.W = W; w2ctx.H = H; w2ctx.rb_bytes = DATA_BYTES;
        w2ctx.rounds = work_rounds; w2ctx.draws_per_round = draws_per_round;
        w2ctx.rpso_h = DECK_MTL4_OBJ_HANDLE(rpso); w2ctx.cs1_h = DECK_MTL4_OBJ_HANDLE(cs1);
        w2ctx.cs2_h = DECK_MTL4_OBJ_HANDLE(cs2); w2ctx.smp_h = DECK_MTL4_OBJ_HANDLE(smp);
        w2ctx.vbuf_h = DECK_MTL4_OBJ_HANDLE(vbuf); w2ctx.xbuf_h = DECK_MTL4_OBJ_HANDLE(xbuf);
        w2ctx.tbuf_h = DECK_MTL4_OBJ_HANDLE(tbuf); w2ctx.seed_h = DECK_MTL4_OBJ_HANDLE(seed);
        w2ctx.rtA_h[0] = DECK_MTL4_OBJ_HANDLE(rtA); w2ctx.mid1_h[0] = DECK_MTL4_OBJ_HANDLE(mid1);
        w2ctx.mid2_h[0] = DECK_MTL4_OBJ_HANDLE(mid2); w2ctx.rtP_h[0] = DECK_MTL4_OBJ_HANDLE(rtP);
        w2ctx.rb_h[0] = DECK_MTL4_OBJ_HANDLE(sharedBuf);

        for (int phase = 0; phase < 16; phase++) @autoreleasepool {
            uint32_t nseg = build_w2_frame(&w2ctx, phase, 0);
            id<MTLCommandBuffer> cb = [q3 commandBuffer];
            encode_wmt_segments_m3(cb, wsegs, nseg);
            id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
            [be copyFromBuffer:sharedBuf sourceOffset:0 toBuffer:bgReadback destinationOffset:0 size:DATA_BYTES];
            [be endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            assert(cb.status == MTLCommandBufferStatusCompleted);
            ref_cksums[phase] = fnv1a_64(bgReadback.contents, DATA_BYTES);
            assert(ref_cksums[phase] != 0);
            memset(bgReadback.contents, 0, DATA_BYTES);
        }
    }

    id<MTLResidencySet> rset = nil;
    DeckMTL4Queue *q4 = NULL;
    if (!is_direct_m3) {
        MTLResidencySetDescriptor *rsd = [[MTLResidencySetDescriptor alloc] init];
        rsd.initialCapacity = 32;
        NSError *rerr = nil;
        rset = [dev newResidencySetWithDescriptor:rsd error:&rerr];
        DECK_MTL4_LOCAL_RELEASE(rsd);
        assert(rset && !rerr);
        [rset addAllocation:sharedBuf];
        [rset addAllocation:bgReadback];
        [rset addAllocation:spinBuf];
        if (work_rounds > 0) {
            [rset addAllocation:vbuf]; [rset addAllocation:xbuf]; [rset addAllocation:tbuf];
            [rset addAllocation:seed]; [rset addAllocation:rtA]; [rset addAllocation:mid1];
            [rset addAllocation:mid2]; [rset addAllocation:rtP];
        }
        [rset commit]; [rset requestResidency];
        q4 = deck_mtl4_queue_create(dev, rset, 16, 0);
        assert(q4 != NULL);
    }

    id<MTLSharedEvent> gpu_ev = [dev newSharedEvent];
    id<MTLSharedEvent> gate_ev = is_pega_gate ? [dev newSharedEvent] : nil;
    uint64_t gpu_serial = 0, mtl3_last_serial = 0, mtl4_last_serial = 0;
    uint64_t gate_seq = 0, gate_gpu_pending = 0;

    double *series = (double *)calloc((size_t)frames, sizeof(double));

    int bad_frames = 0, gpu_errors = 0, stalled_frames = 0, over100 = 0, near4s = 0;
    uint64_t cpu_encode_ns = 0, m3_gpu_ns = 0;
    uint64_t candidates = 0, m4_admitted = 0, m3_replayed = 0;
    uint64_t precheck_reject = 0, lock_reject = 0, wasted_prepares = 0, prepare_cancels = 0;
    uint64_t pega_cost_reject = 0;

    /* Seed sharedBuf = 0 */
    {
        id<MTLCommandBuffer> cb = [q3 commandBuffer];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be fillBuffer:sharedBuf range:NSMakeRange(0, DATA_BYTES) value:0];
        [be endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        assert(cb.status == MTLCommandBufferStatusCompleted);
    }

    const uint64_t init_end_ns = deck_mtl4_now_ns();
    const uint64_t loop_start_ns = init_end_ns;
    int completed = 0;

    for (int f = 0; f < frames; f++) @autoreleasepool {
        const uint64_t t0 = deck_mtl4_now_ns();
        const uint8_t pattern = (uint8_t)((f * 37 + 19) & 255);
        int bg_open_during_cand = 1;
        if (sched_gap16_in && (f % 16) == 0) bg_open_during_cand = 0;
        if (sched_gap16_out && (f % 16) == 0) {
            /* Out-of-phase gap: bg closes & immediately reopens BEFORE candidate checks */
            bg_open_during_cand = 1;
        }

        /* Optional GPU-busy background M3 spin submitted BEFORE candidate window */
        if (sched_gpu_busy) {
            id<MTLCommandBuffer> busy = [q3 commandBuffer];
            if (mtl4_last_serial > 0) [busy encodeWaitForEvent:gpu_ev value:mtl4_last_serial];
            id<MTLComputeCommandEncoder> ce = [busy computeCommandEncoder];
            [ce setComputePipelineState:cSpin];
            [ce setBuffer:spinBuf offset:0 atIndex:0];
            uint32_t cfg[4] = { SPIN_ELEMS, (uint32_t)f, 600u, 17u };
            [ce setBytes:cfg length:16 atIndex:1];
            [ce dispatchThreadgroups:MTLSizeMake(SPIN_ELEMS / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            [ce endEncoding];
            uint64_t bs = ++gpu_serial;
            [busy encodeSignalEvent:gpu_ev value:bs];
            [busy commit];
            mtl3_last_serial = bs;
        }

        /* Background M3 queue opens its consumer CB BEFORE candidate runs */
        id<MTLCommandBuffer> bg_cb = nil;
        uint64_t bg_rec_m4 = 0, bg_gate_val = 0;
        if (bg_open_during_cand) {
            bg_cb = [q3 commandBuffer];
            bg_rec_m4 = mtl4_last_serial;
            if (!is_direct_m3 && bg_rec_m4 > 0)
                [bg_cb encodeWaitForEvent:gpu_ev value:bg_rec_m4];
            if (is_pega_gate) {
                bg_gate_val = ++gate_seq;
                [bg_cb encodeWaitForEvent:gate_ev value:bg_gate_val];
            }
            /* Consumer encodes its read of sharedBuf BEFORE knowing if candidate takes M4! */
            id<MTLBlitCommandEncoder> be = [bg_cb blitCommandEncoder];
            [be copyFromBuffer:sharedBuf sourceOffset:0 toBuffer:bgReadback destinationOffset:0 size:DATA_BYTES];
            [be endEncoding];
        }

        /* Candidate produces frame output into sharedBuf */
        candidates++;
        uint32_t cand_nseg = 0;
        if (work_rounds > 0) {
            cand_nseg = build_w2_frame(&w2ctx, f, 0);
        } else {
            arena_reset(&arena);
            WmtChain fill_ch = {NULL, NULL};
            struct wmtcmd_blit_fillbuffer *fl = arena_alloc(&arena, sizeof(*fl));
            fl->type = WMTBlitCommandFillBuffer;
            fl->buffer = DECK_MTL4_OBJ_HANDLE(sharedBuf);
            fl->offset = 0; fl->length = DATA_BYTES; fl->value = pattern;
            wmt_chain_push(&fill_ch, fl);
            wsegs[0] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_BLIT, .flags = 0,
                                             .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)fill_ch.head };
            cand_nseg = 1;
        }

        int took_m4 = 0;
        id<MTLCommandBuffer> cand_cb = nil;
        if (is_direct_m3) {
            uint64_t te0 = deck_mtl4_now_ns();
            id<MTLCommandBuffer> cb = [q3 commandBuffer];
            encode_wmt_segments_m3(cb, wsegs, cand_nseg);
            uint64_t s = ++gpu_serial;
            [cb encodeSignalEvent:gpu_ev value:s];
            [cb commit];
            cpu_encode_ns += (deck_mtl4_now_ns() - te0);
            cand_cb = cb;
            mtl3_last_serial = s;
            m3_replayed++;
        } else {
            int m3_ready = (!mtl3_last_serial) || (gpu_ev.signaledValue >= mtl3_last_serial);
            int blocked_by_open = is_g10_guard && bg_open_during_cand;
            /* Cost-model gate applies ONLY when PEGA is active and a gated M3 CB is open. */
            int blocked_by_pega_cost = is_pega_gate && bg_open_during_cand &&
                                       pega_min_score > 0 && work_score < pega_min_score;
            if (blocked_by_open || blocked_by_pega_cost || !m3_ready) {
                precheck_reject++;
                if (blocked_by_pega_cost) pega_cost_reject++;
                /* Precheck rejects before op 61 prepare (0 wasted prepares);
                 * fall directly to M3 replay. */
                uint64_t te0 = deck_mtl4_now_ns();
                id<MTLCommandBuffer> cb = [q3 commandBuffer];
                if (mtl4_last_serial > 0) [cb encodeWaitForEvent:gpu_ev value:mtl4_last_serial];
                encode_wmt_segments_m3(cb, wsegs, cand_nseg);
                uint64_t s = ++gpu_serial;
                [cb encodeSignalEvent:gpu_ev value:s];
                [cb commit];
                cpu_encode_ns += (deck_mtl4_now_ns() - te0);
                cand_cb = cb;
                mtl3_last_serial = s;
                m3_replayed++;
            } else {
                /* Split prepare (op 61) + lock recheck + commit (op 62) */
                uint64_t te0 = deck_mtl4_now_ns();
                DeckMTL4WmtBatchReq wr;
                memset(&wr, 0, sizeof(wr));
                wr.segments_ptr = (uint64_t)(uintptr_t)wsegs;
                wr.segment_count = cand_nseg;
                uint32_t tok = deck_mtl4_prepare_wmt_batch(q4, &wr);
                if (!tok) {
                    gpu_errors++;
                    break;
                }
                /* Authoritative check before commit */
                int ready_now = (!mtl3_last_serial) || (gpu_ev.signaledValue >= mtl3_last_serial);
                if ((is_g10_guard && bg_open_during_cand) || !ready_now) {
                    lock_reject++;
                    wasted_prepares++;
                    DeckMTL4CommitPreparedReq cancel = { .prepared_token = tok, .flags = DECK_MTL4_COMMIT_FLAG_CANCEL };
                    deck_mtl4_commit_prepared(q4, &cancel);
                    prepare_cancels++;
                    id<MTLCommandBuffer> cb = [q3 commandBuffer];
                    if (mtl4_last_serial > 0) [cb encodeWaitForEvent:gpu_ev value:mtl4_last_serial];
                    encode_wmt_segments_m3(cb, wsegs, cand_nseg);
                    uint64_t s = ++gpu_serial;
                    [cb encodeSignalEvent:gpu_ev value:s];
                    [cb commit];
                    cand_cb = cb;
                    mtl3_last_serial = s;
                    m3_replayed++;
                } else {
                    uint64_t s = ++gpu_serial;
                    DeckMTL4CommitPreparedReq cr;
                    memset(&cr, 0, sizeof(cr));
                    cr.prepared_token = tok;
                    cr.wait_event_handle = mtl3_last_serial ? DECK_MTL4_OBJ_HANDLE(gpu_ev) : 0;
                    cr.wait_value = mtl3_last_serial;
                    cr.signal_event_handle = DECK_MTL4_OBJ_HANDLE(gpu_ev);
                    cr.signal_value = s;
                    if (!deck_mtl4_commit_prepared(q4, &cr)) {
                        gpu_errors++;
                        break;
                    }
                    mtl4_last_serial = s;
                    m4_admitted++;
                    took_m4 = 1;
                }
                cpu_encode_ns += (deck_mtl4_now_ns() - te0);
            }
        }

        /* Now background M3 consumer commits (or opens+commits if it had a gap) */
        if (!bg_open_during_cand) {
            bg_cb = [q3 commandBuffer];
            if (!is_direct_m3 && mtl4_last_serial > 0)
                [bg_cb encodeWaitForEvent:gpu_ev value:mtl4_last_serial];
            if (is_pega_gate) {
                bg_gate_val = ++gate_seq;
                [bg_cb encodeWaitForEvent:gate_ev value:bg_gate_val];
            }
            id<MTLBlitCommandEncoder> be = [bg_cb blitCommandEncoder];
            [be copyFromBuffer:sharedBuf sourceOffset:0 toBuffer:bgReadback destinationOffset:0 size:DATA_BYTES];
            [be endEncoding];
            bg_rec_m4 = mtl4_last_serial;
        }

        if (is_pega_gate) {
            int need_bridge = (mtl4_last_serial > bg_rec_m4)
                || (gate_gpu_pending > 0 && gate_ev.signaledValue < gate_gpu_pending);
            if (need_bridge) {
#ifdef DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY
                DeckMTL4CommitPreparedReq sr;
                memset(&sr, 0, sizeof(sr));
                sr.flags = DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY;
                sr.signal_event_handle = DECK_MTL4_OBJ_HANDLE(gate_ev);
                sr.signal_value = bg_gate_val;
                if (!deck_mtl4_commit_prepared(q4, &sr)) {
                    gpu_errors++;
                    break;
                }
#else
                pthread_mutex_lock(&q4->lock);
                id<MTL4CommandQueue> m4q = DECK_MTL4_BORROW(q4->queue);
                [m4q signalEvent:gate_ev value:bg_gate_val];
                pthread_mutex_unlock(&q4->lock);
#endif
                gate_gpu_pending = bg_gate_val;
            } else {
                gate_ev.signaledValue = bg_gate_val;
            }
        }
        uint64_t bg_s = ++gpu_serial;
        [bg_cb encodeSignalEvent:gpu_ev value:bg_s];
        [bg_cb commit];
        mtl3_last_serial = bg_s;

        /* Wait for bg_cb completion & verify EVERY SINGLE BYTE (detects stale reads!) */
        if (![gpu_ev waitUntilSignaledValue:bg_s timeoutMS:10000]) {
            gpu_errors++;
            break;
        }
        [bg_cb waitUntilCompleted];
        if (bg_cb.status != MTLCommandBufferStatusCompleted) {
            gpu_errors++;
            break;
        }
        if (bg_cb.GPUEndTime > bg_cb.GPUStartTime)
            m3_gpu_ns += (uint64_t)((bg_cb.GPUEndTime - bg_cb.GPUStartTime) * 1e9);
        if (cand_cb) {
            [cand_cb waitUntilCompleted];
            if (cand_cb.status != MTLCommandBufferStatusCompleted) {
                gpu_errors++;
                break;
            }
            if (cand_cb.GPUEndTime > cand_cb.GPUStartTime)
                m3_gpu_ns += (uint64_t)((cand_cb.GPUEndTime - cand_cb.GPUStartTime) * 1e9);
        }

        /* Verify every byte of bgReadback matches candidate's write! */
        int mismatch = 0;
        if (work_rounds > 0) {
            uint64_t got_ck = fnv1a_64(bgReadback.contents, DATA_BYTES);
            if (got_ck != ref_cksums[f & 15]) {
                mismatch = 1;
                fprintf(stderr, "[w3-mismatch] f=%d variant=%s schedule=%s took_m4=%d expected=0x%016llx got=0x%016llx\n",
                        f, variant, schedule, took_m4, (unsigned long long)ref_cksums[f & 15], (unsigned long long)got_ck);
            }
        } else {
            const uint8_t *got = (const uint8_t *)bgReadback.contents;
            for (size_t i = 0; i < DATA_BYTES; i++) {
                if (got[i] != pattern) { mismatch = 1; break; }
            }
            if (mismatch) {
                fprintf(stderr, "[w3-mismatch] f=%d variant=%s schedule=%s took_m4=%d expected=0x%02x got=0x%02x\n",
                        f, variant, schedule, took_m4, pattern, got[0]);
            }
        }
        if (mismatch) bad_frames++;

        double ms = (double)(deck_mtl4_now_ns() - t0) / 1e6;
        series[f] = ms;
        if (ms > 100.0) over100++;
        if (ms >= 2000.0) stalled_frames++;
        if (ms >= 3500.0) near4s++;
        completed++;
    }

    const uint64_t loop_end_ns = deck_mtl4_now_ns();
    DeckMTL4Stats st; memset(&st, 0, sizeof(st));
    DeckMTL4FeedbackQuery fb; memset(&fb, 0, sizeof(fb));
    if (q4) {
        if (!deck_mtl4_queue_drain_feedback(q4, 10000, 2000)) gpu_errors++;
        deck_mtl4_queue_get_stats(q4, &st);
        deck_mtl4_queue_get_feedback(q4, &fb);
    }
    const uint64_t drain_end_ns = deck_mtl4_now_ns();

    BenchReport rep;
    memset(&rep, 0, sizeof(rep));
    rep.workload = "w3";
    rep.variant = variant;
    rep.schedule = schedule;
    rep.target = frames;
    rep.completed = completed;
    rep.depth = 1;
    rep.draws = work_rounds;
    rep.validate = validate;
    rep.bad_frames = bad_frames;
    rep.gpu_errors = gpu_errors + (int)fb.batches_gpu_errors;
    rep.faulted = (int)fb.faulted;
    rep.m4_done = fb.batches_completed;
    rep.m4_timed = fb.batches_gpu_timed;
    rep.m4_untimed = fb.batches_completed >= fb.batches_gpu_timed ? (fb.batches_completed - fb.batches_gpu_timed) : 0;
    rep.raw_fb_stalls = fb.batches_silent_stalls;
    rep.stalled_frames = stalled_frames;
    rep.over100 = over100;
    rep.near4s = near4s;
    rep.frame0_ms = completed > 0 ? series[0] : 0.0;
    rep.init_ms = (double)(init_end_ns - proc_start_ns) / 1e6;
    rep.loop_ms = (double)(loop_end_ns - loop_start_ns) / 1e6;
    rep.drain_ms = (double)(drain_end_ns - loop_end_ns) / 1e6;
    rep.wall_ms = (double)(drain_end_ns - proc_start_ns) / 1e6;
    rep.cpu_encode_sum_ms = (double)cpu_encode_ns / 1e6;
    rep.gpu_sum_ms = ((double)(m3_gpu_ns + fb.total_gpu_ns)) / 1e6;
    rep.alloc_waits = st.allocator_waits;
    rep.alloc_resets = st.allocator_resets;
    rep.candidates = candidates;
    rep.m4_admitted = m4_admitted;
    rep.m3_replayed = m3_replayed;
    rep.precheck_reject = precheck_reject;
    rep.lock_reject = lock_reject;
    rep.wasted_prepares = wasted_prepares;
    rep.prepare_cancels = prepare_cancels;
    rep.intra_barriers = st.intra_encoder_barriers;
    rep.queue_barriers = st.queue_barriers;
    rep.pega_cost_reject = pega_cost_reject;
    rep.pega_min_score = is_pega_gate ? pega_min_score : 0;
    rep.work_score = work_score;

    emit_report(&rep, series, completed, emit_series);

    free(series);
    free(rpis);
    free(wsegs);
    arena_destroy(&arena);
    if (q4) deck_mtl4_queue_destroy(q4);
    if (rset) { [rset endResidency]; DECK_MTL4_LOCAL_RELEASE(rset); }
    DECK_MTL4_LOCAL_RELEASE(gate_ev);
    DECK_MTL4_LOCAL_RELEASE(gpu_ev);
    DECK_MTL4_LOCAL_RELEASE(spinBuf);
    DECK_MTL4_LOCAL_RELEASE(bgReadback);
    DECK_MTL4_LOCAL_RELEASE(sharedBuf);
    if (work_rounds > 0) {
        DECK_MTL4_LOCAL_RELEASE(rtA); DECK_MTL4_LOCAL_RELEASE(mid1);
        DECK_MTL4_LOCAL_RELEASE(mid2); DECK_MTL4_LOCAL_RELEASE(rtP);
        DECK_MTL4_LOCAL_RELEASE(seed); DECK_MTL4_LOCAL_RELEASE(vbuf);
        DECK_MTL4_LOCAL_RELEASE(xbuf); DECK_MTL4_LOCAL_RELEASE(tbuf);
        DECK_MTL4_LOCAL_RELEASE(smp); DECK_MTL4_LOCAL_RELEASE(cs1);
        DECK_MTL4_LOCAL_RELEASE(cs2); DECK_MTL4_LOCAL_RELEASE(rpso);
    }
    DECK_MTL4_LOCAL_RELEASE(cSpin);
    DECK_MTL4_LOCAL_RELEASE(q3);

    return (completed != frames || rep.bad_frames || rep.gpu_errors || rep.faulted) ? 1 : 0;
}

/* =========================================================================
 * W5: Disjoint Multi-Buffer Blit/Copy Burst + Compute/Blit Chain
 *     Tests barrier narrowing (DECK_MTL4_BARRIER_NARROW=0 vs 1) and unified
 *     Compute+Blit encoding with standalone private buffers ([res heap]==nil)
 *     plus true RAW hazards (Fill->Copy, Copy->Copy, Blit->Compute,
 *     Compute->Blit, Final Fold->Readback) verified byte-exact every frame.
 * ========================================================================= */
enum { W5_STREAMS = 8, W5_RING = 16 };

typedef struct W5BuildCtx {
    BenchArena *arena;
    DeckMTL4WmtSegment *segs;
    size_t buf_u32;
    size_t buf_bytes;
    size_t sum_u32;
    size_t sum_bytes;
    int rounds;
    uint64_t mix_pso_h;
    uint64_t fold_pso_h;
    uint64_t src_h[W5_RING][W5_STREAMS];
    uint64_t mid_h[W5_RING][W5_STREAMS];
    uint64_t out_h[W5_RING][W5_STREAMS];
    uint64_t dst_h[W5_RING][W5_STREAMS];
    uint64_t sum_h[W5_RING];
    uint64_t rb_h[W5_RING];
} W5BuildCtx;

static uint32_t build_w5_frame(const W5BuildCtx *ctx, int fidx, int slot) {
    BenchArena *arena = ctx->arena;
    DeckMTL4WmtSegment *segs = ctx->segs;
    arena_reset(arena);
    const int phase = fidx & 15;
    uint32_t nseg = 0;

    for (int r = 0; r < ctx->rounds; r++) {
        /* Blit Seg A: 8 disjoint fills/copies, then true RAW on src[0..7] into 8 disjoint copies */
        WmtChain ba = {NULL, NULL};
        if (r == 0) {
            for (int k = 0; k < W5_STREAMS; k++) {
                struct wmtcmd_blit_fillbuffer *fl = arena_alloc(arena, sizeof(*fl));
                fl->type = WMTBlitCommandFillBuffer;
                fl->buffer = ctx->src_h[slot][k];
                fl->offset = 0;
                fl->length = ctx->buf_bytes;
                fl->value = (uint8_t)((phase * 29 + k * 19 + 11) & 255);
                wmt_chain_push(&ba, fl);
            }
        } else {
            for (int k = 0; k < W5_STREAMS; k++) {
                struct wmtcmd_blit_copy_from_buffer_to_buffer *cp = arena_alloc(arena, sizeof(*cp));
                cp->type = WMTBlitCommandCopyFromBufferToBuffer;
                cp->src = ctx->dst_h[slot][k];
                cp->src_offset = 0;
                cp->dst = ctx->src_h[slot][(k + 1) & (W5_STREAMS - 1)];
                cp->dst_offset = 0;
                cp->copy_length = ctx->buf_bytes;
                wmt_chain_push(&ba, cp);
            }
        }
        for (int k = 0; k < W5_STREAMS; k++) {
            struct wmtcmd_blit_copy_from_buffer_to_buffer *cp = arena_alloc(arena, sizeof(*cp));
            cp->type = WMTBlitCommandCopyFromBufferToBuffer;
            cp->src = ctx->src_h[slot][k];
            cp->src_offset = 0;
            cp->dst = ctx->mid_h[slot][k];
            cp->dst_offset = 0;
            cp->copy_length = ctx->buf_bytes;
            wmt_chain_push(&ba, cp);
        }
        segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_BLIT, .flags = 0,
            .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)ba.head };

        /* Compute Seg B: Blit->Compute RAW on mid[0..7], 8 disjoint stream mixes -> out[0..7] */
        WmtChain cb = {NULL, NULL};
        struct wmtcmd_compute_setpso *sp = arena_alloc(arena, sizeof(*sp));
        sp->type = WMTComputeCommandSetPSO;
        sp->pso = ctx->mix_pso_h;
        sp->threadgroup_size = (struct WMTSize){64, 1, 1};
        wmt_chain_push(&cb, sp);
        for (int k = 0; k < W5_STREAMS; k++) {
            struct wmtcmd_compute_setbuffer *b0 = arena_alloc(arena, sizeof(*b0));
            b0->type = WMTComputeCommandSetBuffer; b0->index = 0; b0->buffer = ctx->mid_h[slot][k];
            wmt_chain_push(&cb, b0);
            struct wmtcmd_compute_setbuffer *b1 = arena_alloc(arena, sizeof(*b1));
            b1->type = WMTComputeCommandSetBuffer; b1->index = 1; b1->buffer = ctx->out_h[slot][k];
            wmt_chain_push(&cb, b1);
            uint32_t *cfg = arena_alloc(arena, 16);
            cfg[0] = (uint32_t)ctx->buf_u32;
            cfg[1] = (uint32_t)(phase * 97 + r * 31 + k * 13 + 5);
            cfg[2] = (uint32_t)(r * 101 + k * 7 + 3);
            cfg[3] = 0u;
            struct wmtcmd_compute_setbytes *sb = arena_alloc(arena, sizeof(*sb));
            sb->type = WMTComputeCommandSetBytes; sb->index = 2; sb->length = 16; sb->bytes.ptr = cfg;
            wmt_chain_push(&cb, sb);
            struct wmtcmd_compute_dispatch *dp = arena_alloc(arena, sizeof(*dp));
            dp->type = WMTComputeCommandDispatch;
            dp->size = (struct WMTSize){ctx->buf_u32 / 64u, 1, 1};
            wmt_chain_push(&cb, dp);
        }
        segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_COMPUTE, .flags = 0,
            .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)cb.head };

        /* Blit Seg C: Compute->Blit RAW on out[0..7], 8 disjoint copies -> dst[0..7] */
        WmtChain bc = {NULL, NULL};
        for (int k = 0; k < W5_STREAMS; k++) {
            struct wmtcmd_blit_copy_from_buffer_to_buffer *cp = arena_alloc(arena, sizeof(*cp));
            cp->type = WMTBlitCommandCopyFromBufferToBuffer;
            cp->src = ctx->out_h[slot][k];
            cp->src_offset = 0;
            cp->dst = ctx->dst_h[slot][k];
            cp->dst_offset = 0;
            cp->copy_length = ctx->buf_bytes;
            wmt_chain_push(&bc, cp);
        }
        segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_BLIT, .flags = 0,
            .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)bc.head };
    }

    /* Final Compute: fold EVERY uint32_t of all 8 dst buffers -> sumBuf */
    WmtChain cf = {NULL, NULL};
    struct wmtcmd_compute_setpso *fp = arena_alloc(arena, sizeof(*fp));
    fp->type = WMTComputeCommandSetPSO;
    fp->pso = ctx->fold_pso_h;
    fp->threadgroup_size = (struct WMTSize){64, 1, 1};
    wmt_chain_push(&cf, fp);
    for (int k = 0; k < W5_STREAMS; k++) {
        struct wmtcmd_compute_setbuffer *bk = arena_alloc(arena, sizeof(*bk));
        bk->type = WMTComputeCommandSetBuffer; bk->index = (uint8_t)k; bk->buffer = ctx->dst_h[slot][k];
        wmt_chain_push(&cf, bk);
    }
    struct wmtcmd_compute_setbuffer *bs = arena_alloc(arena, sizeof(*bs));
    bs->type = WMTComputeCommandSetBuffer; bs->index = 8; bs->buffer = ctx->sum_h[slot];
    wmt_chain_push(&cf, bs);
    uint32_t *fcfg = arena_alloc(arena, 16);
    fcfg[0] = (uint32_t)ctx->sum_u32;
    fcfg[1] = (uint32_t)(phase * 131 + 17);
    fcfg[2] = (uint32_t)(ctx->buf_u32 / ctx->sum_u32);
    fcfg[3] = 0u;
    struct wmtcmd_compute_setbytes *fsb = arena_alloc(arena, sizeof(*fsb));
    fsb->type = WMTComputeCommandSetBytes; fsb->index = 9; fsb->length = 16; fsb->bytes.ptr = fcfg;
    wmt_chain_push(&cf, fsb);
    struct wmtcmd_compute_dispatch *fdp = arena_alloc(arena, sizeof(*fdp));
    fdp->type = WMTComputeCommandDispatch;
    fdp->size = (struct WMTSize){ctx->sum_u32 / 64u, 1, 1};
    wmt_chain_push(&cf, fdp);
    segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_COMPUTE, .flags = 0,
        .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)cf.head };

    /* Final Blit: sumBuf -> readback */
    WmtChain rb = {NULL, NULL};
    struct wmtcmd_blit_copy_from_buffer_to_buffer *rcp = arena_alloc(arena, sizeof(*rcp));
    rcp->type = WMTBlitCommandCopyFromBufferToBuffer;
    rcp->src = ctx->sum_h[slot];
    rcp->src_offset = 0;
    rcp->dst = ctx->rb_h[slot];
    rcp->dst_offset = 0;
    rcp->copy_length = ctx->sum_bytes;
    wmt_chain_push(&rb, rcp);
    segs[nseg++] = (DeckMTL4WmtSegment){ .kind = DECK_MTL4_WMT_SEG_BLIT, .flags = 0,
        .render_pass_ptr = 0, .cmd_head_ptr = (uint64_t)(uintptr_t)rb.head };
    return nseg;
}

static int run_w5(id<MTLDevice> dev, id<MTLLibrary> lib, const char *variant,
                  int frames, int depth, int rounds, int cold_ref, int validate, int emit_series,
                  uint64_t proc_start_ns) {
    const int is_m3 = !strcmp(variant, "m3");
    const int split_mode = !strcmp(variant, "m4_split");
    assert(is_m3 || !strcmp(variant, "m4_op58") || split_mode);
    if (depth < 1) depth = 1;
    if (depth > W5_RING) depth = W5_RING;
    if (rounds < 1) rounds = 8;

    const size_t BUF_U32 = 16384u;
    const size_t BUF_BYTES = BUF_U32 * sizeof(uint32_t);
    const size_t SUM_U32 = 1024u;
    const size_t SUM_BYTES = SUM_U32 * sizeof(uint32_t);

    id<MTLCommandQueue> qRef = [dev newCommandQueue];
    id<MTLCommandQueue> q3 = cold_ref ? nil : qRef;
    id<MTLComputePipelineState> cMix = make_cpso(dev, lib, @"cs_burst_mix");
    id<MTLComputePipelineState> cFold = make_cpso(dev, lib, @"cs_burst_fold");

    id<MTLBuffer> srcBuf[W5_RING][W5_STREAMS];
    id<MTLBuffer> midBuf[W5_RING][W5_STREAMS];
    id<MTLBuffer> outBuf[W5_RING][W5_STREAMS];
    id<MTLBuffer> dstBuf[W5_RING][W5_STREAMS];
    id<MTLBuffer> sumBuf[W5_RING];
    id<MTLBuffer> rbs[W5_RING];
    for (int s = 0; s < W5_RING; s++) {
        sumBuf[s] = nil;
        rbs[s] = nil;
        for (int k = 0; k < W5_STREAMS; k++) {
            srcBuf[s][k] = nil;
            midBuf[s][k] = nil;
            outBuf[s][k] = nil;
            dstBuf[s][k] = nil;
        }
    }
    for (int s = 0; s < depth; s++) {
        for (int k = 0; k < W5_STREAMS; k++) {
            srcBuf[s][k] = [dev newBufferWithLength:BUF_BYTES options:MTLResourceStorageModePrivate];
            midBuf[s][k] = [dev newBufferWithLength:BUF_BYTES options:MTLResourceStorageModePrivate];
            outBuf[s][k] = [dev newBufferWithLength:BUF_BYTES options:MTLResourceStorageModePrivate];
            dstBuf[s][k] = [dev newBufferWithLength:BUF_BYTES options:MTLResourceStorageModePrivate];
            assert(srcBuf[s][k] && midBuf[s][k] && outBuf[s][k] && dstBuf[s][k]);
            assert(srcBuf[s][k].heap == nil && dstBuf[s][k].heap == nil);
        }
        sumBuf[s] = [dev newBufferWithLength:SUM_BYTES options:MTLResourceStorageModePrivate];
        rbs[s] = [dev newBufferWithLength:SUM_BYTES options:MTLResourceStorageModeShared];
        assert(sumBuf[s] && rbs[s]);
        memset(rbs[s].contents, 0, SUM_BYTES);
    }

    BenchArena arena;
    arena_init(&arena, (size_t)rounds * 8192u + 32u * 1024u);
    const uint32_t max_segs = (uint32_t)(rounds * 3 + 2);
    DeckMTL4WmtSegment *segs = (DeckMTL4WmtSegment *)calloc(max_segs, sizeof(*segs));
    assert(segs != NULL);

    W5BuildCtx w5ctx;
    memset(&w5ctx, 0, sizeof(w5ctx));
    w5ctx.arena = &arena; w5ctx.segs = segs;
    w5ctx.buf_u32 = BUF_U32; w5ctx.buf_bytes = BUF_BYTES;
    w5ctx.sum_u32 = SUM_U32; w5ctx.sum_bytes = SUM_BYTES;
    w5ctx.rounds = rounds;
    w5ctx.mix_pso_h = DECK_MTL4_OBJ_HANDLE(cMix);
    w5ctx.fold_pso_h = DECK_MTL4_OBJ_HANDLE(cFold);
    for (int s = 0; s < depth; s++) {
        for (int k = 0; k < W5_STREAMS; k++) {
            w5ctx.src_h[s][k] = DECK_MTL4_OBJ_HANDLE(srcBuf[s][k]);
            w5ctx.mid_h[s][k] = DECK_MTL4_OBJ_HANDLE(midBuf[s][k]);
            w5ctx.out_h[s][k] = DECK_MTL4_OBJ_HANDLE(outBuf[s][k]);
            w5ctx.dst_h[s][k] = DECK_MTL4_OBJ_HANDLE(dstBuf[s][k]);
        }
        w5ctx.sum_h[s] = DECK_MTL4_OBJ_HANDLE(sumBuf[s]);
        w5ctx.rb_h[s] = DECK_MTL4_OBJ_HANDLE(rbs[s]);
    }

    /* Precompute exact M3 reference checksums across all 16 phase patterns */
    uint64_t ref_cksums[16] = {0};
    for (int phase = 0; phase < 16; phase++) @autoreleasepool {
        uint32_t nseg = build_w5_frame(&w5ctx, phase, 0);
        id<MTLCommandBuffer> cb = [qRef commandBuffer];
        encode_wmt_segments_m3(cb, segs, nseg);
        [cb commit];
        [cb waitUntilCompleted];
        assert(cb.status == MTLCommandBufferStatusCompleted);
        ref_cksums[phase] = fnv1a_64(rbs[0].contents, SUM_BYTES);
        assert(ref_cksums[phase] != 0);
        memset(rbs[0].contents, 0, SUM_BYTES);
    }
    if (cold_ref) {
        DECK_MTL4_LOCAL_RELEASE(qRef);
        qRef = nil;
    }

    id<MTLResidencySet> rset = nil;
    DeckMTL4Queue *q4 = NULL;
    if (is_m3) {
        if (cold_ref) q3 = [dev newCommandQueue];
    } else {
        MTLResidencySetDescriptor *rsd = [[MTLResidencySetDescriptor alloc] init];
        rsd.initialCapacity = (NSUInteger)(depth * (W5_STREAMS * 4 + 2) + 16);
        NSError *rerr = nil;
        rset = [dev newResidencySetWithDescriptor:rsd error:&rerr];
        DECK_MTL4_LOCAL_RELEASE(rsd);
        assert(rset && !rerr);
        for (int s = 0; s < depth; s++) {
            for (int k = 0; k < W5_STREAMS; k++) {
                [rset addAllocation:srcBuf[s][k]];
                [rset addAllocation:midBuf[s][k]];
                [rset addAllocation:outBuf[s][k]];
                [rset addAllocation:dstBuf[s][k]];
            }
            [rset addAllocation:sumBuf[s]];
            [rset addAllocation:rbs[s]];
        }
        [rset commit];
        [rset requestResidency];
        q4 = deck_mtl4_queue_create(dev, rset, 16, 0);
        assert(q4 != NULL);
    }

    id<MTLSharedEvent> ev = [dev newSharedEvent];
    double *series = (double *)calloc((size_t)frames, sizeof(double));
    uint64_t slot_serial[W5_RING] = {0};
    int slot_phase[W5_RING];
    id<MTLCommandBuffer> slot_cb[W5_RING];
    for (int s = 0; s < W5_RING; s++) { slot_phase[s] = -1; slot_cb[s] = nil; }

    int bad_frames = 0, gpu_errors = 0, stalled_frames = 0, over100 = 0, near4s = 0;
    uint64_t cpu_encode_ns = 0, m3_gpu_ns = 0;
    const uint64_t init_end_ns = deck_mtl4_now_ns();
    const uint64_t loop_start_ns = init_end_ns;
    int completed = 0;

    for (int f = 0; f < frames; f++) @autoreleasepool {
        int slot = f % depth;
        const uint64_t t0 = deck_mtl4_now_ns();
        if (slot_serial[slot] > 0) {
            if (![ev waitUntilSignaledValue:slot_serial[slot] timeoutMS:10000]) { gpu_errors++; break; }
            if (is_m3 && slot_cb[slot]) {
                [slot_cb[slot] waitUntilCompleted];
                if (slot_cb[slot].status != MTLCommandBufferStatusCompleted) gpu_errors++;
                else if (slot_cb[slot].GPUEndTime > slot_cb[slot].GPUStartTime)
                    m3_gpu_ns += (uint64_t)((slot_cb[slot].GPUEndTime - slot_cb[slot].GPUStartTime) * 1e9);
                DECK_MTL4_LOCAL_RELEASE(slot_cb[slot]);
                slot_cb[slot] = nil;
            }
            if (fnv1a_64(rbs[slot].contents, SUM_BYTES) != ref_cksums[slot_phase[slot]]) bad_frames++;
        }

        uint32_t nseg = build_w5_frame(&w5ctx, f, slot);
        uint64_t sig = (uint64_t)(f + 1);
        if (is_m3) {
            uint64_t te0 = deck_mtl4_now_ns();
            id<MTLCommandBuffer> cb = [q3 commandBuffer];
            encode_wmt_segments_m3(cb, segs, nseg);
            [cb encodeSignalEvent:ev value:sig];
            [cb commit];
            cpu_encode_ns += (deck_mtl4_now_ns() - te0);
#if !DECK_MTL4_ARC
            [cb retain];
#endif
            slot_cb[slot] = cb;
        } else {
            uint64_t te0 = deck_mtl4_now_ns();
            int ok = submit_wmt_m4(q4, segs, nseg, 0u, split_mode, nil, 0, ev, sig);
            cpu_encode_ns += (deck_mtl4_now_ns() - te0);
            if (!ok) { gpu_errors++; break; }
        }
        slot_serial[slot] = sig;
        slot_phase[slot] = f & 15;

        if (depth == 1) {
            if (![ev waitUntilSignaledValue:sig timeoutMS:10000]) { gpu_errors++; break; }
            if (is_m3 && slot_cb[slot]) {
                [slot_cb[slot] waitUntilCompleted];
                if (slot_cb[slot].status != MTLCommandBufferStatusCompleted) gpu_errors++;
                else if (slot_cb[slot].GPUEndTime > slot_cb[slot].GPUStartTime)
                    m3_gpu_ns += (uint64_t)((slot_cb[slot].GPUEndTime - slot_cb[slot].GPUStartTime) * 1e9);
                DECK_MTL4_LOCAL_RELEASE(slot_cb[slot]);
                slot_cb[slot] = nil;
            }
            if (fnv1a_64(rbs[slot].contents, SUM_BYTES) != ref_cksums[slot_phase[slot]]) bad_frames++;
            slot_serial[slot] = 0;
        }
        double ms = (double)(deck_mtl4_now_ns() - t0) / 1e6;
        series[f] = ms;
        if (ms > 100.0) over100++;
        if (ms >= 2000.0) stalled_frames++;
        if (ms >= 3500.0) near4s++;
        completed++;
    }

    const uint64_t loop_end_ns = deck_mtl4_now_ns();
    for (int s = 0; s < depth; s++) {
        if (slot_serial[s] > 0) {
            if (![ev waitUntilSignaledValue:slot_serial[s] timeoutMS:10000]) gpu_errors++;
            else {
                if (is_m3 && slot_cb[s]) {
                    [slot_cb[s] waitUntilCompleted];
                    if (slot_cb[s].status != MTLCommandBufferStatusCompleted) gpu_errors++;
                    else if (slot_cb[s].GPUEndTime > slot_cb[s].GPUStartTime)
                        m3_gpu_ns += (uint64_t)((slot_cb[s].GPUEndTime - slot_cb[s].GPUStartTime) * 1e9);
                }
                if (fnv1a_64(rbs[s].contents, SUM_BYTES) != ref_cksums[slot_phase[s]]) bad_frames++;
            }
            if (slot_cb[s]) { DECK_MTL4_LOCAL_RELEASE(slot_cb[s]); slot_cb[s] = nil; }
            slot_serial[s] = 0;
        }
    }

    DeckMTL4Stats st; memset(&st, 0, sizeof(st));
    DeckMTL4FeedbackQuery fb; memset(&fb, 0, sizeof(fb));
    if (q4) {
        if (!deck_mtl4_queue_drain_feedback(q4, 10000, 2000)) gpu_errors++;
        deck_mtl4_queue_get_stats(q4, &st);
        deck_mtl4_queue_get_feedback(q4, &fb);
    }
    const uint64_t drain_end_ns = deck_mtl4_now_ns();

    BenchReport rep;
    memset(&rep, 0, sizeof(rep));
    rep.workload = "w5";
    rep.variant = variant;
    rep.schedule = "blit_burst";
    rep.target = frames;
    rep.completed = completed;
    rep.depth = depth;
    rep.draws = rounds;
    rep.validate = validate;
    rep.bad_frames = bad_frames;
    rep.gpu_errors = gpu_errors + (int)fb.batches_gpu_errors;
    rep.faulted = (int)fb.faulted;
    rep.m4_done = fb.batches_completed;
    rep.m4_timed = fb.batches_gpu_timed;
    rep.m4_untimed = fb.batches_completed >= fb.batches_gpu_timed ? (fb.batches_completed - fb.batches_gpu_timed) : 0;
    rep.raw_fb_stalls = fb.batches_silent_stalls;
    rep.stalled_frames = stalled_frames;
    rep.over100 = over100;
    rep.near4s = near4s;
    rep.frame0_ms = completed > 0 ? series[0] : 0.0;
    rep.init_ms = (double)(init_end_ns - proc_start_ns) / 1e6;
    rep.loop_ms = (double)(loop_end_ns - loop_start_ns) / 1e6;
    rep.drain_ms = (double)(drain_end_ns - loop_end_ns) / 1e6;
    rep.wall_ms = (double)(drain_end_ns - proc_start_ns) / 1e6;
    rep.cpu_encode_sum_ms = (double)cpu_encode_ns / 1e6;
    rep.gpu_sum_ms = is_m3 ? ((double)m3_gpu_ns / 1e6) : ((double)fb.total_gpu_ns / 1e6);
    rep.alloc_waits = st.allocator_waits;
    rep.alloc_resets = st.allocator_resets;
    rep.candidates = (uint64_t)completed;
    rep.m4_admitted = is_m3 ? 0 : st.batches_submitted;
    rep.m3_replayed = is_m3 ? (uint64_t)completed : 0;
    rep.intra_barriers = st.intra_encoder_barriers;
    rep.queue_barriers = st.queue_barriers;
    rep.unique_bufs = depth * (W5_STREAMS * 4 + 2);
    rep.work_score = rounds * (W5_STREAMS * 3 + W5_STREAMS * 2) + 3;
    rep.cold_ref = cold_ref;

    emit_report(&rep, series, completed, emit_series);

    free(series);
    free(segs);
    arena_destroy(&arena);
    if (q4) deck_mtl4_queue_destroy(q4);
    if (rset) { [rset endResidency]; DECK_MTL4_LOCAL_RELEASE(rset); }
    DECK_MTL4_LOCAL_RELEASE(ev);
    for (int s = 0; s < depth; s++) {
        for (int k = 0; k < W5_STREAMS; k++) {
            DECK_MTL4_LOCAL_RELEASE(srcBuf[s][k]);
            DECK_MTL4_LOCAL_RELEASE(midBuf[s][k]);
            DECK_MTL4_LOCAL_RELEASE(outBuf[s][k]);
            DECK_MTL4_LOCAL_RELEASE(dstBuf[s][k]);
        }
        DECK_MTL4_LOCAL_RELEASE(sumBuf[s]);
        DECK_MTL4_LOCAL_RELEASE(rbs[s]);
    }
    DECK_MTL4_LOCAL_RELEASE(cFold);
    DECK_MTL4_LOCAL_RELEASE(cMix);
    if (q3) DECK_MTL4_LOCAL_RELEASE(q3);

    return (completed != frames || rep.bad_frames || rep.gpu_errors || rep.faulted) ? 1 : 0;
}

int main(int argc, char **argv) {
    const uint64_t proc_start_ns = deck_mtl4_now_ns();
    @autoreleasepool {
        const char *workload = NULL;
        const char *variant = NULL;
        const char *schedule = "cpu_open";
        int frames = 128;
        int draws = 1024;
        int draws_set = 0;
        int depth = 1;
        int rounds = -1;
        int working_set = 640;
        int unique_buffers = 0;
        int pega_min_score = 0;
        int pega_min_score_set = 0;
        int auto_res = 0;
        int round_robin = 0;
        int cold_ref = 0;
        int emit_series = 0;

        for (int i = 1; i < argc; i++) {
            if (!strcmp(argv[i], "--workload") && i + 1 < argc) workload = argv[++i];
            else if (!strcmp(argv[i], "--variant") && i + 1 < argc) variant = argv[++i];
            else if (!strcmp(argv[i], "--schedule") && i + 1 < argc) schedule = argv[++i];
            else if (!strcmp(argv[i], "--frames") && i + 1 < argc) frames = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--draws") && i + 1 < argc) { draws = atoi(argv[++i]); draws_set = 1; }
            else if (!strcmp(argv[i], "--depth") && i + 1 < argc) depth = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--rounds") && i + 1 < argc) rounds = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--working-set") && i + 1 < argc) working_set = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--unique-buffers") && i + 1 < argc) unique_buffers = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--pega-min-score") && i + 1 < argc) { pega_min_score = atoi(argv[++i]); pega_min_score_set = 1; }
            else if (!strcmp(argv[i], "--auto-res")) auto_res = 1;
            else if (!strcmp(argv[i], "--round-robin")) round_robin = 1;
            else if (!strcmp(argv[i], "--cold-ref")) cold_ref = 1;
            else if (!strcmp(argv[i], "--series")) emit_series = 1;
            else {
                fprintf(stderr, "Unknown arg: %s\n", argv[i]);
                return 2;
            }
        }
        if (!pega_min_score_set) {
            const char *pe = getenv("BENCH_PEGA_MIN_SCORE");
            if (!pe || !pe[0]) pe = getenv("MADEIRA_MTL4_PEGA_MIN_SCORE");
            if (pe && pe[0]) pega_min_score = atoi(pe);
        }
        if (!workload || !variant || frames < 1 || frames > 1000000) {
            fprintf(stderr, "usage: DeckMetal4Bench --workload w1|w2|w3|w4|w5 --variant <v> "
                            "[--frames N] [--draws D] [--depth K] [--rounds R] "
                            "[--working-set W] [--unique-buffers U] [--pega-min-score S] "
                            "[--schedule cpu_open|gpu_busy|gap16_inphase|gap16_outphase] "
                            "[--auto-res] [--round-robin] [--cold-ref] [--series]\n");
            return 2;
        }

        const char *dbg = getenv("MTL_DEBUG_LAYER");
        int validate = (dbg && strcmp(dbg, "0") != 0) ? 1 : 0;

        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        assert(dev != nil && deck_mtl4_available(dev) == 1);
        deck_mtl4_set_override_mode(DECK_MTL4_MODE_ON);

        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:kBenchShaders options:nil error:&err];
        if (!lib) { NSLog(@"Shader compile error: %@", err); abort(); }

        int rc = 2;
        if (!strcmp(workload, "w1")) {
            rc = run_w1(dev, lib, variant, frames, draws, depth, working_set, unique_buffers, auto_res,
                        cold_ref, validate, emit_series, proc_start_ns);
        } else if (!strcmp(workload, "w2")) {
            rc = run_w2_or_w4(dev, lib, "w2", variant, frames, depth, rounds >= 0 ? rounds : 8, round_robin,
                              cold_ref, validate, emit_series, proc_start_ns);
        } else if (!strcmp(workload, "w3")) {
            rc = run_w3(dev, lib, variant, schedule, frames, rounds >= 0 ? rounds : 0,
                        draws_set ? draws : 1, pega_min_score, validate, emit_series, proc_start_ns);
        } else if (!strcmp(workload, "w4")) {
            rc = run_w2_or_w4(dev, lib, "w4", variant, frames, depth, rounds >= 0 ? rounds : 4, 1,
                              cold_ref, validate, emit_series, proc_start_ns);
        } else if (!strcmp(workload, "w5")) {
            rc = run_w5(dev, lib, variant, frames, depth, rounds >= 0 ? rounds : 8,
                        cold_ref, validate, emit_series, proc_start_ns);
        } else {
            fprintf(stderr, "Unknown workload: %s\n", workload);
        }

        DECK_MTL4_LOCAL_RELEASE(lib);
        deck_mtl4_set_override_mode(-1);
        return rc;
    }
}
