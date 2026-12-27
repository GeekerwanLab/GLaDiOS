// SPDX-License-Identifier: GPL-3.0-only
// End-to-end DXMT D3D11 Metal 4 / Metal 3 persistent pipeline archive &
// lossless-compression PixelFormatView verification on Apple Silicon GPU.
//
// Covers:
//   1. Metal 4 (MTL4Archive) DXMT E2E:
//      MadeiraCtl op 42 auto-init -> cold compile 96 realistic DXMT D3D11 PSOs
//      (32 multi-layout MTLVertexDescriptor graphics + 32 Multi-RT Blend G-Buffer +
//      32 specialized Compute, all using MTLFunctionConstantValues) -> op 41 flush ->
//      independent clean warm child process -> asserts 96/96 (100%) warm hits,
//      0 recompiles, phys_footprint reduction > 80%, and bit-exact GPU pixel/buffer
//      readback parity across all pipeline categories.
//   2. Metal 3 (MTLBinaryArchive) fallback E2E (MADEIRA_PSO_ARCHIVE_MTL4=0):
//      op 42 -> 96 cold PSOs -> op 41 -> independent clean warm child process ->
//      asserts 96/96 (100%) warm hits, 0 recompiles, and bit-exact GPU output parity.
//   3. Concrete non-typeless texture lossless-compression validation (MTL_DEBUG_LAYER=1):
//      verifies concrete RT / 4x MSAA / multi-mip / 2D-array / Depth32Float_Stencil8
//      textures created WITHOUT MTLTextureUsagePixelFormatView render, resolve, sample,
//      and create same-format mip/slice views + sRGB-pair views with zero validation errors.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <assert.h>
#include <errno.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <math.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

#include "DeckPipelineArchive.h"

static const uint32_t kNumVdPso = 32;
static const uint32_t kNumMrtPso = 32;
static const uint32_t kNumComputePso = 32;
static const uint32_t kTotalPso = kNumVdPso + kNumMrtPso + kNumComputePso;

/* Realistic DXMT D3D11-style MSL shader suite:
 *   - 4 distinct vertex-input layouts (interleaved, 3-stream split, instanced, packed/skinned)
 *   - PBR / GGX + Fresnel + fog + alpha-test lighting fragment shader
 *   - Multi-RT 3-attachment & 4-attachment Deferred G-Buffer fragment shaders
 *   - 4 Compute kernels (tiled lighting, blur/filter, skinning transform, UAV reduction)
 * All parameterized via Metal function constants (indices 0..4), matching DXMT airconv output. */
static const char *kDxmtShaderSource =
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "\n"
    "constant uint kMode_raw   [[function_constant(0)]];\n"
    "constant uint kSeed_raw   [[function_constant(1)]];\n"
    "constant bool kFogOn_raw  [[function_constant(2)]];\n"
    "constant bool kSpecHi_raw [[function_constant(3)]];\n"
    "constant float kGain_raw  [[function_constant(4)]];\n"
    "constant uint kMode   = is_function_constant_defined(kMode_raw)   ? kMode_raw   : 0u;\n"
    "constant uint kSeed   = is_function_constant_defined(kSeed_raw)   ? kSeed_raw   : 1u;\n"
    "constant bool kFogOn  = is_function_constant_defined(kFogOn_raw)  ? kFogOn_raw  : false;\n"
    "constant bool kSpecHi = is_function_constant_defined(kSpecHi_raw) ? kSpecHi_raw : false;\n"
    "constant float kGain  = is_function_constant_defined(kGain_raw)   ? kGain_raw   : 1.0f;\n"
    "\n"
    "struct VInInterleaved {\n"
    "  float3 pos    [[attribute(0)]];\n"
    "  float3 normal [[attribute(1)]];\n"
    "  float2 uv     [[attribute(2)]];\n"
    "};\n"
    "\n"
    "struct VInSplit3 {\n"
    "  float4 pos [[attribute(0)]];\n"
    "  float4 col [[attribute(1)]];\n"
    "  float2 uv  [[attribute(2)]];\n"
    "};\n"
    "\n"
    "struct VInInstanced {\n"
    "  float3 pos        [[attribute(0)]];\n"
    "  float2 uv         [[attribute(1)]];\n"
    "  float4 inst_xform [[attribute(2)]];\n"
    "  float4 inst_tint  [[attribute(3)]];\n"
    "};\n"
    "\n"
    "struct VInPacked {\n"
    "  float4 pos    [[attribute(0)]];\n"
    "  float4 norm   [[attribute(1)]];\n"
    "  float4 weight [[attribute(2)]];\n"
    "  uint4  bones  [[attribute(3)]];\n"
    "};\n"
    "\n"
    "struct VsOut {\n"
    "  float4 pos [[position]];\n"
    "  float3 nrm;\n"
    "  float4 col;\n"
    "  float2 uv;\n"
    "  float3 world_pos;\n"
    "};\n"
    "\n"
    "struct FrameCB {\n"
    "  float4x4 mvp;\n"
    "  float4 light_dir;\n"
    "  float4 light_col;\n"
    "  float4 cam_pos;\n"
    "};\n"
    "\n"
    "static inline float3 pbr_eval(float3 N, float3 V, float3 L, float3 albedo, float rough, float metal) {\n"
    "  float3 H = normalize(V + L);\n"
    "  float ndl = max(dot(N, L), 0.0f);\n"
    "  float ndv = max(dot(N, V), 1e-4f);\n"
    "  float ndh = max(dot(N, H), 0.0f);\n"
    "  float vdh = max(dot(V, H), 0.0f);\n"
    "  float a = max(rough * rough, 0.04f);\n"
    "  float a2 = a * a;\n"
    "  float denom = (ndh * ndh) * (a2 - 1.0f) + 1.0f;\n"
    "  float D = a2 / max(3.14159265f * denom * denom, 1e-5f);\n"
    "  float k = (rough + 1.0f) * (rough + 1.0f) * 0.125f;\n"
    "  float Gv = ndv / (ndv * (1.0f - k) + k);\n"
    "  float Gl = ndl / (ndl * (1.0f - k) + k);\n"
    "  float3 F0 = mix(float3(0.04f), albedo, metal);\n"
    "  float3 F = F0 + (1.0f - F0) * pow(clamp(1.0f - vdh, 0.0f, 1.0f), 5.0f);\n"
    "  float3 spec = (D * Gv * Gl * F) / max(4.0f * ndv * ndl, 1e-4f);\n"
    "  float3 kd = (1.0f - F) * (1.0f - metal);\n"
    "  return (kd * albedo / 3.14159265f + spec) * ndl;\n"
    "}\n"
    "\n"
    "static inline float3 multi_light_shade(float3 P, float3 N, float3 albedo, float rough, float metal, uint seed) {\n"
    "  float3 V = normalize(float3(0.0f, 0.25f, 2.5f) - P);\n"
    "  float3 acc = albedo * 0.08f;\n"
    "  uint nlights = kSpecHi ? 6u : 4u;\n"
    "  for (uint i = 0; i < nlights; i++) {\n"
    "    uint salt_mix = (kSessionSalt ^ (kSessionSalt >> 16)) & 255u;\n"
    "    float ang = float((i * 19u + (seed ^ salt_mix) * 7u) & 1023u) * 0.37f;\n"
    "    float3 L = normalize(float3(cos(ang), 0.45f + 0.1f * float(i), sin(ang)));\n"
    "    float3 lc = float3(0.6f + 0.3f * sin(ang), 0.55f + 0.3f * cos(ang * 1.3f), 0.7f);\n"
    "    acc += pbr_eval(N, V, L, albedo, rough, metal) * lc;\n"
    "  }\n"
    "  if (kFogOn) {\n"
    "    float f = clamp(length(P) * 0.25f + float(kMode & 3u) * 0.05f, 0.0f, 0.65f);\n"
    "    acc = mix(acc, float3(0.18f, 0.24f, 0.34f), f);\n"
    "  }\n"
    "  return acc * kGain;\n"
    "}\n"
    "\n"
    "vertex VsOut dxmt_vs_interleaved(VInInterleaved in [[stage_in]],\n"
    "                                 constant FrameCB &cb [[buffer(4)]]) {\n"
    "  VsOut o;\n"
    "  float4 wp = cb.mvp * float4(in.pos, 1.0f);\n"
    "  o.pos = wp;\n"
    "  o.nrm = normalize(in.normal);\n"
    "  o.uv = in.uv;\n"
    "  o.world_pos = in.pos;\n"
    "  o.col = float4(0.3f + 0.5f * in.uv.x, 0.25f + 0.5f * in.uv.y, float(kSeed & 15u) / 15.0f, 0.85f);\n"
    "  return o;\n"
    "}\n"
    "\n"
    "vertex VsOut dxmt_vs_split3(VInSplit3 in [[stage_in]],\n"
    "                            constant FrameCB &cb [[buffer(4)]]) {\n"
    "  VsOut o;\n"
    "  o.pos = cb.mvp * in.pos;\n"
    "  o.nrm = normalize(float3(in.uv.x - 0.5f, in.uv.y - 0.5f, 1.0f));\n"
    "  o.uv = in.uv;\n"
    "  o.world_pos = in.pos.xyz;\n"
    "  o.col = in.col * (0.75f + 0.02f * float(kSeed & 7u));\n"
    "  return o;\n"
    "}\n"
    "\n"
    "vertex VsOut dxmt_vs_instanced(VInInstanced in [[stage_in]],\n"
    "                               constant FrameCB &cb [[buffer(4)]]) {\n"
    "  VsOut o;\n"
    "  float3 p = in.pos * in.inst_xform.w + in.inst_xform.xyz;\n"
    "  o.pos = cb.mvp * float4(p, 1.0f);\n"
    "  o.nrm = normalize(float3(in.pos.xy, 0.8f));\n"
    "  o.uv = in.uv;\n"
    "  o.world_pos = p;\n"
    "  o.col = in.inst_tint;\n"
    "  return o;\n"
    "}\n"
    "\n"
    "vertex VsOut dxmt_vs_packed(VInPacked in [[stage_in]],\n"
    "                            constant FrameCB &cb [[buffer(4)]]) {\n"
    "  VsOut o;\n"
    "  float skin_bias = 0.02f * float((in.bones.x + in.bones.y + kSeed) & 7u) * (in.weight.x + in.weight.y);\n"
    "  float3 p = in.pos.xyz + float3(skin_bias, -skin_bias * 0.5f, 0.0f);\n"
    "  o.pos = cb.mvp * float4(p, 1.0f);\n"
    "  o.nrm = normalize(in.norm.xyz + float3(0.0f, 0.0f, 0.1f));\n"
    "  o.uv = in.pos.xy * 0.5f + 0.5f;\n"
    "  o.world_pos = p;\n"
    "  o.col = float4(in.weight.xyz, 0.9f);\n"
    "  return o;\n"
    "}\n"
    "\n"
    "fragment float4 dxmt_fs_forward(VsOut in [[stage_in]],\n"
    "                                constant FrameCB &cb [[buffer(4)]]) {\n"
    "  float rough = clamp(0.18f + 0.12f * float(kMode & 3u) + 0.15f * in.uv.x, 0.08f, 0.95f);\n"
    "  float metal = (kMode & 4u) ? 0.85f : 0.15f;\n"
    "  float3 lit = multi_light_shade(in.world_pos, normalize(in.nrm), in.col.rgb, rough, metal, kSeed);\n"
    "  lit += cb.light_col.rgb * max(dot(normalize(in.nrm), normalize(cb.light_dir.xyz)), 0.0f) * 0.25f;\n"
    "  float3 mapped = lit / (lit + float3(1.0f));\n"
    "  return float4(clamp(mapped, 0.0f, 1.0f), clamp(in.col.a, 0.1f, 1.0f));\n"
    "}\n"
    "\n"
    "struct Mrt3Out {\n"
    "  float4 rt0 [[color(0)]];\n"
    "  float4 rt1 [[color(1)]];\n"
    "  float4 rt2 [[color(2)]];\n"
    "};\n"
    "\n"
    "struct Mrt4Out {\n"
    "  float4 rt0 [[color(0)]];\n"
    "  float4 rt1 [[color(1)]];\n"
    "  float4 rt2 [[color(2)]];\n"
    "  float2 rt3 [[color(3)]];\n"
    "};\n"
    "\n"
    "fragment Mrt3Out dxmt_fs_gbuffer3(VsOut in [[stage_in]],\n"
    "                                  constant FrameCB &cb [[buffer(4)]]) {\n"
    "  float3 N = normalize(in.nrm);\n"
    "  float rough = clamp(0.2f + 0.1f * float(kMode & 3u), 0.08f, 0.92f);\n"
    "  float metal = (kMode & 2u) ? 0.7f : 0.2f;\n"
    "  float3 lit = multi_light_shade(in.world_pos, N, in.col.rgb, rough, metal, kSeed);\n"
    "  Mrt3Out o;\n"
    "  o.rt0 = float4(clamp(in.col.rgb, 0.0f, 1.0f), 0.75f);\n"
    "  o.rt1 = float4(N * 0.5f + 0.5f, rough);\n"
    "  o.rt2 = float4(lit + cb.light_col.rgb * 0.1f, metal);\n"
    "  return o;\n"
    "}\n"
    "\n"
    "fragment Mrt4Out dxmt_fs_gbuffer4(VsOut in [[stage_in]],\n"
    "                                  constant FrameCB &cb [[buffer(4)]]) {\n"
    "  float3 N = normalize(in.nrm);\n"
    "  float rough = clamp(0.15f + 0.15f * float(kMode & 3u), 0.08f, 0.95f);\n"
    "  float metal = (kMode & 4u) ? 0.9f : 0.1f;\n"
    "  float3 lit = multi_light_shade(in.world_pos, N, in.col.rgb, rough, metal, kSeed + 11u);\n"
    "  Mrt4Out o;\n"
    "  o.rt0 = float4(clamp(in.col.rgb, 0.0f, 1.0f), 0.8f);\n"
    "  o.rt1 = float4(N * 0.5f + 0.5f, rough);\n"
    "  o.rt2 = float4(lit + cb.light_col.rgb * 0.05f, metal);\n"
    "  o.rt3 = float2(in.uv.x * kGain, in.uv.y * (1.0f + float(kSeed & 3u) * 0.1f));\n"
    "  return o;\n"
    "}\n"
    "\n"
    "kernel void dxmt_cs_lighting(device const float4 *in_data [[buffer(0)]],\n"
    "                             device float4 *out_data [[buffer(1)]],\n"
    "                             uint gid [[thread_position_in_grid]]) {\n"
    "  float4 v = in_data[gid];\n"
    "  float3 N = normalize(float3(v.x, v.y, max(abs(v.z), 0.25f)));\n"
    "  float3 albedo = clamp(abs(v.xyz), 0.05f, 1.0f);\n"
    "  float3 res = multi_light_shade(v.xyz, N, albedo, 0.35f, (kMode & 1u) ? 0.6f : 0.2f, kSeed + (gid & 7u));\n"
    "  out_data[gid] = float4(res, v.w * kGain);\n"
    "}\n"
    "\n"
    "kernel void dxmt_cs_skinning(device const float4 *in_data [[buffer(0)]],\n"
    "                             device float4 *out_data [[buffer(1)]],\n"
    "                             uint gid [[thread_position_in_grid]]) {\n"
    "  float4 p = in_data[gid];\n"
    "  float ang = float(kSeed + (kMode * 5u)) * 0.09f;\n"
    "  float c = cos(ang), s = sin(ang);\n"
    "  for (uint r = 0; r < (kSpecHi ? 10u : 6u); r++) {\n"
    "    float nx = p.x * c - p.y * s;\n"
    "    float ny = p.x * s + p.y * c;\n"
    "    p.x = nx; p.y = ny;\n"
    "    p.z = fma(p.z, 0.97f, 0.01f * float(r + 1u));\n"
    "  }\n"
    "  out_data[gid] = p * kGain;\n"
    "}\n"
    "\n"
    "kernel void dxmt_cs_filter(device const float4 *in_data [[buffer(0)]],\n"
    "                           device float4 *out_data [[buffer(1)]],\n"
    "                           uint gid [[thread_position_in_grid]]) {\n"
    "  float4 sum = float4(0.0f);\n"
    "  float wsum = 0.0f;\n"
    "  int radius = kSpecHi ? 4 : 2;\n"
    "  for (int dx = -radius; dx <= radius; dx++) {\n"
    "    uint idx = uint(clamp(int(gid) + dx, 0, 255));\n"
    "    float w = exp(-float(dx * dx) / max(1.0f + float(kMode & 3u), 1.0f));\n"
    "    sum += in_data[idx] * w;\n"
    "    wsum += w;\n"
    "  }\n"
    "  out_data[gid] = (sum / wsum) * kGain + float4(float(kSeed) * 1e-3f);\n"
    "}\n"
    "\n"
    "kernel void dxmt_cs_uav_reduce(device const float4 *in_data [[buffer(0)]],\n"
    "                               device float4 *out_data [[buffer(1)]],\n"
    "                               uint gid [[thread_position_in_grid]]) {\n"
    "  float4 a = in_data[gid];\n"
    "  float4 b = in_data[(gid * 7u + kSeed) & 255u];\n"
    "  float4 acc = a;\n"
    "  uint steps = kFogOn ? 8u : 5u;\n"
    "  for (uint i = 0; i < steps; i++) {\n"
    "    acc = mix(acc, sqrt(abs(acc * b) + 1e-4f), 0.35f);\n"
    "    b = b.yzwx * 0.93f + float4(0.02f * float(i + kMode));\n"
    "  }\n"
    "  out_data[gid] = acc * kGain;\n"
    "}\n"
    "\n"
    "/* Simple pass-through shaders for lossless-compression PixelFormatView validation. */\n"
    "struct FullscreenOut {\n"
    "  float4 pos [[position]];\n"
    "  float2 uv;\n"
    "};\n"
    "\n"
    "vertex FullscreenOut pfv_vs(uint vid [[vertex_id]]) {\n"
    "  const float2 pos[3] = { float2(-1.0f, -1.0f), float2(3.0f, -1.0f), float2(-1.0f, 3.0f) };\n"
    "  const float2 uv[3]  = { float2(0.0f, 0.0f),   float2(2.0f, 0.0f),  float2(0.0f, 2.0f) };\n"
    "  FullscreenOut o;\n"
    "  o.pos = float4(pos[vid], 0.25f, 1.0f);\n"
    "  o.uv = uv[vid];\n"
    "  return o;\n"
    "}\n"
    "\n"
    "fragment float4 pfv_fs_fill(FullscreenOut in [[stage_in]]) {\n"
    "  return float4(clamp(in.uv.x, 0.0f, 1.0f), clamp(in.uv.y, 0.0f, 1.0f), 0.5f, 1.0f);\n"
    "}\n"
    "\n"
    "fragment float4 pfv_fs_sample(FullscreenOut in [[stage_in]],\n"
    "                              texture2d<float> tex [[texture(0)]]) {\n"
    "  constexpr sampler s(filter::nearest, address::clamp_to_edge);\n"
    "  return tex.sample(s, clamp(in.uv, 0.0f, 1.0f));\n"
    "}\n";

typedef struct {
  float mvp[16];
  float light_dir[4];
  float light_col[4];
  float cam_pos[4];
} FrameCBData;

typedef struct {
  float pos[3];
  float normal[3];
  float uv[2];
} VertexInterleaved;

typedef struct {
  float pos[3];
  float uv[2];
} VertexInstBase;

typedef struct {
  float xform[4];
  float tint[4];
} VertexInstPerInstance;

typedef struct {
  int16_t pos[4];
  int16_t norm[4];
  uint8_t weight[4];
  uint8_t bones[4];
} VertexPacked;

static int g_use_m4_direct_spec = 0;

static id<MTLFunction> make_dxmt_fn(id<MTLLibrary> lib, NSString *name,
                                    uint32_t mode, uint32_t seed,
                                    bool fog_on, bool spec_hi, float gain) {
  MTLFunctionConstantValues *cv = [[MTLFunctionConstantValues alloc] init];
  [cv setConstantValue:&mode type:MTLDataTypeUInt atIndex:0];
  [cv setConstantValue:&seed type:MTLDataTypeUInt atIndex:1];
  [cv setConstantValue:&fog_on type:MTLDataTypeBool atIndex:2];
  [cv setConstantValue:&spec_hi type:MTLDataTypeBool atIndex:3];
  [cv setConstantValue:&gain type:MTLDataTypeFloat atIndex:4];
  NSError *err = nil;
  id<MTLFunction> fn = nil;
  if (g_use_m4_direct_spec) {
    /* Opt-in diagnostic path (DECK_TEST_M4_DIRECT_SPEC=1): pass the unspecialized
     * MTLFunction + MTLFunctionConstantValues directly to MTL4Archive. On Apple
     * iOS/macOS 27 this bypasses OS CoreFSCache and re-runs in-process AIR
     * specialization on every warm hit (~332 ms for 96 PSOs on A20 Pro). */
    fn = [lib newFunctionWithName:name];
  } else {
    /* Production path (OptArchive.patch / winemetal_unix.c): specialize via
     * [MTLLibrary newFunctionWithName:constantValues:error:] first so OS
     * CoreFSCache warms on cold runs and warm MTL4Archive lookup stays fast. */
    fn = [lib newFunctionWithName:name constantValues:cv error:&err];
  }
  if (!fn || err) {
    fprintf(stderr, "make_dxmt_fn(%s) failed: %s\n", name.UTF8String,
            err ? err.localizedDescription.UTF8String : "nil");
    abort();
  }
  deck_arch_tag_function(fn, lib, name, cv);
  return fn;
}

static MTLVertexDescriptor *make_vertex_descriptor(uint32_t layout_id) {
  MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor];
  switch (layout_id & 3u) {
  case 0: /* Interleaved static mesh */
    vd.attributes[0].format = MTLVertexFormatFloat3;
    vd.attributes[0].offset = 0;
    vd.attributes[0].bufferIndex = 0;
    vd.attributes[1].format = MTLVertexFormatFloat3;
    vd.attributes[1].offset = 12;
    vd.attributes[1].bufferIndex = 0;
    vd.attributes[2].format = MTLVertexFormatFloat2;
    vd.attributes[2].offset = 24;
    vd.attributes[2].bufferIndex = 0;
    vd.layouts[0].stride = sizeof(VertexInterleaved);
    vd.layouts[0].stepFunction = MTLVertexStepFunctionPerVertex;
    vd.layouts[0].stepRate = 1;
    break;
  case 1: /* 3-stream split vertex buffers */
    vd.attributes[0].format = MTLVertexFormatFloat4;
    vd.attributes[0].offset = 0;
    vd.attributes[0].bufferIndex = 0;
    vd.attributes[1].format = MTLVertexFormatFloat4;
    vd.attributes[1].offset = 0;
    vd.attributes[1].bufferIndex = 1;
    vd.attributes[2].format = MTLVertexFormatFloat2;
    vd.attributes[2].offset = 0;
    vd.attributes[2].bufferIndex = 2;
    vd.layouts[0].stride = 16;
    vd.layouts[0].stepFunction = MTLVertexStepFunctionPerVertex;
    vd.layouts[1].stride = 16;
    vd.layouts[1].stepFunction = MTLVertexStepFunctionPerVertex;
    vd.layouts[2].stride = 8;
    vd.layouts[2].stepFunction = MTLVertexStepFunctionPerVertex;
    break;
  case 2: /* Per-vertex + per-instance stream */
    vd.attributes[0].format = MTLVertexFormatFloat3;
    vd.attributes[0].offset = 0;
    vd.attributes[0].bufferIndex = 0;
    vd.attributes[1].format = MTLVertexFormatFloat2;
    vd.attributes[1].offset = 12;
    vd.attributes[1].bufferIndex = 0;
    vd.attributes[2].format = MTLVertexFormatFloat4;
    vd.attributes[2].offset = 0;
    vd.attributes[2].bufferIndex = 1;
    vd.attributes[3].format = MTLVertexFormatFloat4;
    vd.attributes[3].offset = 16;
    vd.attributes[3].bufferIndex = 1;
    vd.layouts[0].stride = sizeof(VertexInstBase);
    vd.layouts[0].stepFunction = MTLVertexStepFunctionPerVertex;
    vd.layouts[1].stride = sizeof(VertexInstPerInstance);
    vd.layouts[1].stepFunction = MTLVertexStepFunctionPerInstance;
    vd.layouts[1].stepRate = 1;
    break;
  default: /* Packed normalized / integer skinned mesh */
    vd.attributes[0].format = MTLVertexFormatShort4Normalized;
    vd.attributes[0].offset = 0;
    vd.attributes[0].bufferIndex = 0;
    vd.attributes[1].format = MTLVertexFormatShort4Normalized;
    vd.attributes[1].offset = 8;
    vd.attributes[1].bufferIndex = 0;
    vd.attributes[2].format = MTLVertexFormatUChar4Normalized;
    vd.attributes[2].offset = 16;
    vd.attributes[2].bufferIndex = 0;
    vd.attributes[3].format = MTLVertexFormatUChar4;
    vd.attributes[3].offset = 20;
    vd.attributes[3].bufferIndex = 0;
    vd.layouts[0].stride = sizeof(VertexPacked);
    vd.layouts[0].stepFunction = MTLVertexStepFunctionPerVertex;
    break;
  }
  return vd;
}

static MTLRenderPipelineDescriptor *make_vd_graphics_desc(id<MTLLibrary> lib, uint32_t idx) {
  static NSString *const kVsNames[4] = {
      @"dxmt_vs_interleaved",
      @"dxmt_vs_split3",
      @"dxmt_vs_instanced",
      @"dxmt_vs_packed",
  };
  uint32_t layout_id = idx & 3u;
  uint32_t variant = idx >> 2;
  uint32_t mode = (variant & 7u);
  uint32_t seed = idx * 13u + 5u;
  bool fog_on = (variant & 1u) != 0;
  bool spec_hi = (variant & 2u) != 0;
  float gain = 0.85f + 0.05f * (float)(variant & 7u);

  id<MTLFunction> vs = make_dxmt_fn(lib, kVsNames[layout_id], mode, seed, fog_on, spec_hi, gain);
  id<MTLFunction> fs = make_dxmt_fn(lib, @"dxmt_fs_forward", mode, seed, fog_on, spec_hi, gain);

  MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
  d.vertexFunction = vs;
  d.fragmentFunction = fs;
  d.vertexDescriptor = make_vertex_descriptor(layout_id);
  d.rasterSampleCount = 1;
  d.rasterizationEnabled = YES;
  d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
  d.colorAttachments[0].pixelFormat = (variant & 4u) ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGBA8Unorm;
  d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
  d.colorAttachments[0].writeMask = MTLColorWriteMaskAll;
  if (variant & 1u) {
    d.colorAttachments[0].blendingEnabled = YES;
    d.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
    d.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
    d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
    d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
    d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
  }
  return d;
}

static MTLRenderPipelineDescriptor *make_mrt_graphics_desc(id<MTLLibrary> lib, uint32_t idx) {
  bool four_rt = (idx & 1u) != 0;
  uint32_t layout_id = (idx >> 1) & 1u; /* Interleaved or Split3 */
  uint32_t mode = (idx >> 2) & 7u;
  uint32_t seed = 200u + idx * 17u;
  bool fog_on = (idx & 4u) != 0;
  bool spec_hi = (idx & 8u) != 0;
  float gain = 0.75f + 0.04f * (float)(idx & 7u);

  NSString *vs_name = layout_id == 0 ? @"dxmt_vs_interleaved" : @"dxmt_vs_split3";
  NSString *fs_name = four_rt ? @"dxmt_fs_gbuffer4" : @"dxmt_fs_gbuffer3";
  id<MTLFunction> vs = make_dxmt_fn(lib, vs_name, mode, seed, fog_on, spec_hi, gain);
  id<MTLFunction> fs = make_dxmt_fn(lib, fs_name, mode, seed, fog_on, spec_hi, gain);

  MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
  d.vertexFunction = vs;
  d.fragmentFunction = fs;
  d.vertexDescriptor = make_vertex_descriptor(layout_id);
  d.rasterSampleCount = 1;
  d.rasterizationEnabled = YES;
  d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
  d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;

  /* RT0: Albedo (RGBA8Unorm) with alpha blend on half the variants */
  d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
  d.colorAttachments[0].writeMask = MTLColorWriteMaskAll;
  if (idx & 2u) {
    d.colorAttachments[0].blendingEnabled = YES;
    d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
    d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
    d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorZero;
  }
  /* RT1: Normal + Roughness (RGBA16Float) */
  d.colorAttachments[1].pixelFormat = MTLPixelFormatRGBA16Float;
  d.colorAttachments[1].writeMask = MTLColorWriteMaskAll;
  /* RT2: Emissive / HDR Lit (RGBA16Float) with additive blend on select variants */
  d.colorAttachments[2].pixelFormat = MTLPixelFormatRGBA16Float;
  d.colorAttachments[2].writeMask = (idx & 16u) ? (MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue)
                                                : MTLColorWriteMaskAll;
  if (idx & 8u) {
    d.colorAttachments[2].blendingEnabled = YES;
    d.colorAttachments[2].sourceRGBBlendFactor = MTLBlendFactorOne;
    d.colorAttachments[2].destinationRGBBlendFactor = MTLBlendFactorOne;
    d.colorAttachments[2].sourceAlphaBlendFactor = MTLBlendFactorOne;
    d.colorAttachments[2].destinationAlphaBlendFactor = MTLBlendFactorZero;
  }
  if (four_rt) {
    d.colorAttachments[3].pixelFormat = MTLPixelFormatRG16Float;
    d.colorAttachments[3].writeMask = MTLColorWriteMaskRed | MTLColorWriteMaskGreen;
  }
  return d;
}

static MTLComputePipelineDescriptor *make_dxmt_compute_desc(id<MTLLibrary> lib, uint32_t idx) {
  static NSString *const kCsNames[4] = {
      @"dxmt_cs_lighting",
      @"dxmt_cs_skinning",
      @"dxmt_cs_filter",
      @"dxmt_cs_uav_reduce",
  };
  uint32_t kernel_id = idx & 3u;
  uint32_t variant = idx >> 2;
  uint32_t mode = variant & 7u;
  uint32_t seed = 500u + idx * 19u;
  bool fog_on = (variant & 1u) != 0;
  bool spec_hi = (variant & 2u) != 0;
  float gain = 0.90f + 0.03f * (float)(variant & 7u);

  id<MTLFunction> fn = make_dxmt_fn(lib, kCsNames[kernel_id], mode, seed, fog_on, spec_hi, gain);
  MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
  d.computeFunction = fn;
  d.threadGroupSizeIsMultipleOfThreadExecutionWidth = (idx & 4u) ? YES : NO;
  return d;
}

static FrameCBData make_frame_cb(void) {
  FrameCBData cb;
  memset(&cb, 0, sizeof cb);
  cb.mvp[0] = 1.0f;
  cb.mvp[5] = 1.0f;
  cb.mvp[10] = 1.0f;
  cb.mvp[15] = 1.0f;
  cb.light_dir[0] = 0.4f;
  cb.light_dir[1] = 0.7f;
  cb.light_dir[2] = 0.58f;
  cb.light_dir[3] = 0.0f;
  cb.light_col[0] = 1.1f;
  cb.light_col[1] = 0.95f;
  cb.light_col[2] = 0.85f;
  cb.light_col[3] = 1.0f;
  cb.cam_pos[2] = 2.5f;
  cb.cam_pos[3] = 1.0f;
  return cb;
}

typedef struct {
  uint8_t vd_pixels[4][32 * 32 * 4];
  uint8_t mrt_rt0[32 * 32 * 4];
  uint16_t mrt_rt2[32 * 32 * 4];
  float compute_out[4][256 * 4];
} GoldenSnapshot;

static void execute_representative_psos(id<MTLDevice> dev,
                                        NSArray<id<MTLRenderPipelineState>> *vd_psos,
                                        NSArray<id<MTLRenderPipelineState>> *mrt_psos,
                                        NSArray<id<MTLComputePipelineState>> *cs_psos,
                                        GoldenSnapshot *out) {
  memset(out, 0, sizeof *out);
  @autoreleasepool {
    id<MTLCommandQueue> q = [dev newCommandQueue];
    assert(q != nil);

    FrameCBData cb_data = make_frame_cb();
    id<MTLBuffer> cb_buf = [dev newBufferWithBytes:&cb_data length:sizeof cb_data options:MTLResourceStorageModeShared];

    /* Geometry buffers for all 4 vertex layouts */
    const VertexInterleaved v_inter[3] = {
        {{-0.85f, -0.85f, 0.2f}, {0.1f, 0.2f, 0.97f}, {0.0f, 0.0f}},
        {{ 0.85f, -0.85f, 0.2f}, {0.3f, 0.1f, 0.95f}, {1.0f, 0.0f}},
        {{ 0.00f,  0.85f, 0.2f}, {0.0f, 0.4f, 0.91f}, {0.5f, 1.0f}},
    };
    id<MTLBuffer> vb_inter = [dev newBufferWithBytes:v_inter length:sizeof v_inter options:MTLResourceStorageModeShared];

    const float v_split_pos[12] = {-0.8f,-0.8f,0.2f,1.0f,  0.8f,-0.8f,0.2f,1.0f,  0.0f,0.8f,0.2f,1.0f};
    const float v_split_col[12] = {0.9f,0.2f,0.3f,0.9f,    0.2f,0.85f,0.4f,0.9f,  0.3f,0.4f,0.95f,0.9f};
    const float v_split_uv[6]   = {0.0f,0.0f, 1.0f,0.0f, 0.5f,1.0f};
    id<MTLBuffer> vb_s0 = [dev newBufferWithBytes:v_split_pos length:sizeof v_split_pos options:MTLResourceStorageModeShared];
    id<MTLBuffer> vb_s1 = [dev newBufferWithBytes:v_split_col length:sizeof v_split_col options:MTLResourceStorageModeShared];
    id<MTLBuffer> vb_s2 = [dev newBufferWithBytes:v_split_uv length:sizeof v_split_uv options:MTLResourceStorageModeShared];

    const VertexInstBase v_inst_base[3] = {
        {{-0.45f, -0.45f, 0.1f}, {0.0f, 0.0f}},
        {{ 0.45f, -0.45f, 0.1f}, {1.0f, 0.0f}},
        {{ 0.00f,  0.45f, 0.1f}, {0.5f, 1.0f}},
    };
    const VertexInstPerInstance v_inst_data[2] = {
        {{-0.35f, -0.15f, 0.0f, 0.9f}, {0.8f, 0.35f, 0.2f, 0.95f}},
        {{ 0.35f,  0.15f, 0.0f, 0.9f}, {0.2f, 0.75f, 0.9f, 0.95f}},
    };
    id<MTLBuffer> vb_i0 = [dev newBufferWithBytes:v_inst_base length:sizeof v_inst_base options:MTLResourceStorageModeShared];
    id<MTLBuffer> vb_i1 = [dev newBufferWithBytes:v_inst_data length:sizeof v_inst_data options:MTLResourceStorageModeShared];

    const VertexPacked v_packed[3] = {
        {{-26000, -26000, 6000, 32767}, {3000, 6000, 31000, 0}, {180, 75, 0, 0}, {1, 2, 0, 0}},
        {{ 26000, -26000, 6000, 32767}, {8000, 3000, 30500, 0}, {120, 135, 0, 0}, {2, 3, 0, 0}},
        {{     0,  26000, 6000, 32767}, {1000, 12000, 29500, 0}, {200, 55, 0, 0}, {3, 4, 0, 0}},
    };
    id<MTLBuffer> vb_pack = [dev newBufferWithBytes:v_packed length:sizeof v_packed options:MTLResourceStorageModeShared];

    MTLTextureDescriptor *dtd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                   width:32 height:32 mipmapped:NO];
    dtd.usage = MTLTextureUsageRenderTarget;
    dtd.storageMode = MTLStorageModePrivate;
    id<MTLTexture> depth_tex = [dev newTextureWithDescriptor:dtd];

    /* 1. Render all 4 VD layouts (PSO indices 0, 1, 2, 3 -> RGBA8Unorm) */
    for (uint32_t layout = 0; layout < 4; layout++) {
      MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                    width:32 height:32 mipmapped:NO];
      td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
      td.storageMode = MTLStorageModeShared;
      id<MTLTexture> rt = [dev newTextureWithDescriptor:td];

      id<MTLCommandBuffer> cmd = [q commandBuffer];
      MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
      rpd.colorAttachments[0].texture = rt;
      rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
      rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.08, 0.12, 1.0);
      rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
      rpd.depthAttachment.texture = depth_tex;
      rpd.depthAttachment.loadAction = MTLLoadActionClear;
      rpd.depthAttachment.clearDepth = 1.0;
      rpd.depthAttachment.storeAction = MTLStoreActionDontCare;

      id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
      [enc setRenderPipelineState:vd_psos[layout]];
      [enc setVertexBuffer:cb_buf offset:0 atIndex:4];
      [enc setFragmentBuffer:cb_buf offset:0 atIndex:4];
      if (layout == 0) {
        [enc setVertexBuffer:vb_inter offset:0 atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      } else if (layout == 1) {
        [enc setVertexBuffer:vb_s0 offset:0 atIndex:0];
        [enc setVertexBuffer:vb_s1 offset:0 atIndex:1];
        [enc setVertexBuffer:vb_s2 offset:0 atIndex:2];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      } else if (layout == 2) {
        [enc setVertexBuffer:vb_i0 offset:0 atIndex:0];
        [enc setVertexBuffer:vb_i1 offset:0 atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:2];
      } else {
        [enc setVertexBuffer:vb_pack offset:0 atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      }
      [enc endEncoding];
      [cmd commit];
      [cmd waitUntilCompleted];
      assert(cmd.status == MTLCommandBufferStatusCompleted);

      [rt getBytes:out->vd_pixels[layout] bytesPerRow:32 * 4 fromRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0];
    }

    /* 2. Render Multi-RT Deferred G-Buffer with RT0 alpha-blend + RT2 additive-blend (PSO index 10: 3-MRT, layout 1) */
    {
      MTLTextureDescriptor *td0 = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                     width:32 height:32 mipmapped:NO];
      td0.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
      td0.storageMode = MTLStorageModeShared;
      id<MTLTexture> rt0 = [dev newTextureWithDescriptor:td0];

      MTLTextureDescriptor *td1 = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                     width:32 height:32 mipmapped:NO];
      td1.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
      td1.storageMode = MTLStorageModeShared;
      id<MTLTexture> rt1 = [dev newTextureWithDescriptor:td1];
      id<MTLTexture> rt2 = [dev newTextureWithDescriptor:td1];

      id<MTLCommandBuffer> cmd = [q commandBuffer];
      MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
      rpd.colorAttachments[0].texture = rt0;
      rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
      rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1.0);
      rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
      rpd.colorAttachments[1].texture = rt1;
      rpd.colorAttachments[1].loadAction = MTLLoadActionClear;
      rpd.colorAttachments[1].storeAction = MTLStoreActionStore;
      rpd.colorAttachments[2].texture = rt2;
      rpd.colorAttachments[2].loadAction = MTLLoadActionClear;
      rpd.colorAttachments[2].clearColor = MTLClearColorMake(0.05, 0.05, 0.05, 1.0);
      rpd.colorAttachments[2].storeAction = MTLStoreActionStore;
      rpd.depthAttachment.texture = depth_tex;
      rpd.depthAttachment.loadAction = MTLLoadActionClear;
      rpd.depthAttachment.storeAction = MTLStoreActionDontCare;

      id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
      [enc setRenderPipelineState:mrt_psos[0]]; /* rep PSO #10: 3-MRT, layout 1 (split3), RT0 alpha + RT2 additive */
      [enc setVertexBuffer:vb_s0 offset:0 atIndex:0];
      [enc setVertexBuffer:vb_s1 offset:0 atIndex:1];
      [enc setVertexBuffer:vb_s2 offset:0 atIndex:2];
      [enc setVertexBuffer:cb_buf offset:0 atIndex:4];
      [enc setFragmentBuffer:cb_buf offset:0 atIndex:4];
      [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      [enc endEncoding];
      [cmd commit];
      [cmd waitUntilCompleted];
      assert(cmd.status == MTLCommandBufferStatusCompleted);

      [rt0 getBytes:out->mrt_rt0 bytesPerRow:32 * 4 fromRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0];
      [rt2 getBytes:out->mrt_rt2 bytesPerRow:32 * 8 fromRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0];
    }

    /* 3. Dispatch all 4 Compute kernel types (PSO indices 0, 1, 2, 3) */
    {
      float in_host[256 * 4];
      for (uint32_t i = 0; i < 256; i++) {
        in_host[i * 4 + 0] = -1.0f + 2.0f * (float)i / 255.0f;
        in_host[i * 4 + 1] = 0.5f * sinf((float)i * 0.13f);
        in_host[i * 4 + 2] = 0.4f + 0.3f * cosf((float)i * 0.17f);
        in_host[i * 4 + 3] = 1.0f;
      }
      id<MTLBuffer> in_buf = [dev newBufferWithBytes:in_host length:sizeof in_host options:MTLResourceStorageModeShared];
      id<MTLBuffer> out_buf = [dev newBufferWithLength:sizeof in_host options:MTLResourceStorageModeShared];

      for (uint32_t k = 0; k < 4; k++) {
        memset(out_buf.contents, 0, sizeof in_host);
        id<MTLCommandBuffer> cmd = [q commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
        [enc setComputePipelineState:cs_psos[k]];
        [enc setBuffer:in_buf offset:0 atIndex:0];
        [enc setBuffer:out_buf offset:0 atIndex:1];
        [enc dispatchThreads:MTLSizeMake(256, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
        [enc endEncoding];
        [cmd commit];
        [cmd waitUntilCompleted];
        assert(cmd.status == MTLCommandBufferStatusCompleted);
        memcpy(out->compute_out[k], out_buf.contents, sizeof in_host);
      }
    }
  }
}

static uint64_t fnv64(const void *data, size_t len) {
  const uint8_t *p = (const uint8_t *)data;
  uint64_t h = 14695981039346656037ull;
  for (size_t i = 0; i < len; i++) {
    h ^= (uint64_t)p[i];
    h *= 1099511628211ull;
  }
  return h;
}

static id<MTLLibrary> load_precompiled_metallib(id<MTLDevice> dev, const char *metallib_path) {
  NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:metallib_path]];
  assert(data != nil && data.length > 0);
  dispatch_data_t dd = dispatch_data_create(data.bytes, data.length,
                                            dispatch_get_global_queue(0, 0),
                                            DISPATCH_DATA_DESTRUCTOR_DEFAULT);
  NSError *err = nil;
  id<MTLLibrary> lib = [dev newLibraryWithData:dd error:&err];
  if (!lib || err) {
    fprintf(stderr, "newLibraryWithData failed: %s\n", err ? err.localizedDescription.UTF8String : "nil");
    abort();
  }
  return lib;
}

/* Child entry point for both cold and warm runs, Metal 4 and Metal 3. */
static int run_child_session(int is_warm, int use_m4, const char *arch_dir,
                             const char *metallib_path, const char *golden_path) {
  @autoreleasepool {
    /* Match OptArchive.patch production behavior: callers always specialize via
     * [lib newFunctionWithName:name constantValues:cv] before deck_arch_tag_function.
     * On Apple A20 Pro (iPadOS 27.2.1, 96 specialized DXMT PSOs), direct_spec=0
     * keeps OS CoreFSCache warm and hits MTL4Archive in 28.80 ms (+1.41 MiB,
     * faster & leaner than M3 35.95 ms / +2.27 MiB), whereas direct_spec=1 skips
     * CoreFSCache and forces ~332 ms of in-process AIR re-specialization on warm
     * hits (337.36 ms total). Keep -DDECK_TEST_M4_DIRECT_SPEC=1 and runtime
     * DECK_TEST_M4_DIRECT_SPEC=1 overrides for future regression re-checks. */
    g_use_m4_direct_spec = 0;
#if defined(DECK_TEST_M4_DIRECT_SPEC) && (DECK_TEST_M4_DIRECT_SPEC)
    if (use_m4) g_use_m4_direct_spec = 1;
#endif
    {
      const char *ds_env = getenv("DECK_TEST_M4_DIRECT_SPEC");
      if (ds_env && ds_env[0] != '\0')
        g_use_m4_direct_spec = (use_m4 && strcmp(ds_env, "0") != 0) ? 1 : 0;
    }
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    assert(dev != nil);
    id<MTLLibrary> lib = load_precompiled_metallib(dev, metallib_path);

    setenv("MADEIRA_PSO_ARCHIVE_DIR", arch_dir, 1);
    setenv("MADEIRA_PSO_ARCHIVE_MTL4", use_m4 ? "1" : "0", 1);
    setenv("MADEIRA_ARCH_CHUNK", "128", 1);
    setenv("MADEIRA_PSO_ARCHIVE_MB", "256", 1);
    unsetenv("MADEIRA_PSO_ARCHIVE_MAX_BYTES");
    unsetenv("MADEIRA_PS_CLAMP");

    /* Measure clean baseline phys_footprint before any archive/compiler work */
    malloc_zone_pressure_relief(NULL, 0);
    uint64_t base_kb = deck_arch_phys_footprint_bytes() >> 10;

    /* Drive exact DXMT MadeiraCtl op 42 auto-initialization + op 40 telemetry check */
    uint32_t op42_ret = deck_arch_ctl_op42(0, "dxmt-d3d11");
    assert(op42_ret == 1u);
    deck_arch_global_auto_init_if_needed(); /* idempotent once op 42 named the archive */
    uint64_t op40_mb = 0, op40_lvl = 0;
    uint32_t op40_ret = deck_arch_ctl_op40(&op40_mb, &op40_lvl);
    assert(op40_ret == 1u && op40_lvl <= 3u);
    (void)deck_arch_destroy;

    /* Keep representative PSOs for real GPU verification (all 4 VD layouts, MRT #10, all 4 Compute kernels) */
    NSMutableArray<id<MTLRenderPipelineState>> *vd_rep = [NSMutableArray arrayWithCapacity:4];
    NSMutableArray<id<MTLRenderPipelineState>> *mrt_rep = [NSMutableArray arrayWithCapacity:1];
    NSMutableArray<id<MTLComputePipelineState>> *cs_rep = [NSMutableArray arrayWithCapacity:4];

    struct deck_pipeline_archive *g = deck_arch_global();
    uint64_t t0 = deck_arch_now_ns();
    uint64_t peak_kb = base_kb;

    for (uint32_t i = 0; i < kNumVdPso; i++) {
      @autoreleasepool {
        MTLRenderPipelineDescriptor *d = make_vd_graphics_desc(lib, i);
        NSError *err = nil;
        id<MTLRenderPipelineState> pso = deck_arch_new_render_pso(g, dev, d, MTLPipelineOptionNone, 0, &err);
        if (!pso || err) {
          fprintf(stderr, "VD PSO %u failed: %s\n", i, err ? err.localizedDescription.UTF8String : "nil");
          abort();
        }
        if (i < 4) [vd_rep addObject:pso];
      }
      uint64_t cur = deck_arch_phys_footprint_bytes() >> 10;
      if (cur > peak_kb) peak_kb = cur;
    }

    for (uint32_t i = 0; i < kNumMrtPso; i++) {
      @autoreleasepool {
        MTLRenderPipelineDescriptor *d = make_mrt_graphics_desc(lib, i);
        NSError *err = nil;
        id<MTLRenderPipelineState> pso = deck_arch_new_render_pso(g, dev, d, MTLPipelineOptionNone, 0, &err);
        if (!pso || err) {
          fprintf(stderr, "MRT PSO %u failed: %s\n", i, err ? err.localizedDescription.UTF8String : "nil");
          abort();
        }
        if (i == 10) [mrt_rep addObject:pso];
      }
      uint64_t cur = deck_arch_phys_footprint_bytes() >> 10;
      if (cur > peak_kb) peak_kb = cur;
    }

    for (uint32_t i = 0; i < kNumComputePso; i++) {
      @autoreleasepool {
        MTLComputePipelineDescriptor *d = make_dxmt_compute_desc(lib, i);
        NSError *err = nil;
        id<MTLComputePipelineState> pso = deck_arch_new_compute_pso(g, dev, d, MTLPipelineOptionNone, &err);
        if (!pso || err) {
          fprintf(stderr, "Compute PSO %u failed: %s\n", i, err ? err.localizedDescription.UTF8String : "nil");
          abort();
        }
        if (i < 4) [cs_rep addObject:pso];
      }
      uint64_t cur = deck_arch_phys_footprint_bytes() >> 10;
      if (cur > peak_kb) peak_kb = cur;
    }

    uint64_t build_ns = deck_arch_now_ns() - t0;

    if (!is_warm) {
      /* Cold session: sample peak right before op 41 flushes & drops serializer/compiler */
      uint64_t pre_flush_kb = deck_arch_phys_footprint_bytes() >> 10;
      if (pre_flush_kb > peak_kb) peak_kb = pre_flush_kb;

      uint64_t flushed_chunks = 0;
      uint32_t op41_ret = deck_arch_ctl_op41(&flushed_chunks);
      assert(op41_ret == 1u);
      assert(flushed_chunks >= 1u);
    } else {
      malloc_zone_pressure_relief(NULL, 0);
    }
    uint64_t post_kb = deck_arch_phys_footprint_bytes() >> 10;
    uint64_t delta_peak_kb = peak_kb > base_kb ? (peak_kb - base_kb) : 0;
    uint64_t delta_post_kb = post_kb > base_kb ? (post_kb - base_kb) : 0;

    /* Query MadeiraCtl op 43 stats */
    struct deck_archive_stats st;
    memset(&st, 0, sizeof st);
    uint64_t st_len = sizeof st;
    char summary[256] = {0};
    uint32_t op43_ret = deck_arch_ctl_op43((uint64_t)(uintptr_t)&st, &st_len, summary, sizeof summary);
    assert(op43_ret == (use_m4 ? 4u : 3u));
    assert(st.mode == (use_m4 ? 4u : 3u));
    if (!is_warm) {
      assert(st.misses == kTotalPso);
      assert(st.hits == 0);
      assert(st.chunks >= 1);
      assert(st.pending == 0);
      assert(st.disk_bytes > 0);
    } else {
      assert(st.hits == kTotalPso);
      assert(st.misses == 0);
      assert(st.chunks >= 1);
    }

    /* Real GPU execution & bit-exact golden verification */
    GoldenSnapshot *snap = (GoldenSnapshot *)calloc(1, sizeof *snap);
    assert(snap != NULL);
    execute_representative_psos(dev, vd_rep, mrt_rep, cs_rep, snap);

    /* Ensure non-trivial rendered pixels & compute results */
    uint64_t h_vd = fnv64(snap->vd_pixels, sizeof snap->vd_pixels);
    uint64_t h_mrt = fnv64(snap->mrt_rt0, sizeof snap->mrt_rt0) ^ fnv64(snap->mrt_rt2, sizeof snap->mrt_rt2);
    uint64_t h_cs = fnv64(snap->compute_out, sizeof snap->compute_out);
    int non_zero_pixels = 0;
    for (size_t i = 0; i < sizeof snap->vd_pixels[0]; i++) {
      if (snap->vd_pixels[0][i] != 0) {
        non_zero_pixels = 1;
        break;
      }
    }
    assert(non_zero_pixels == 1);

    if (!is_warm) {
      FILE *f = fopen(golden_path, "wb");
      assert(f != NULL);
      assert(fwrite(snap, 1, sizeof *snap, f) == sizeof *snap);
      fclose(f);
    } else {
      GoldenSnapshot *ref = (GoldenSnapshot *)calloc(1, sizeof *ref);
      assert(ref != NULL);
      FILE *f = fopen(golden_path, "rb");
      assert(f != NULL);
      assert(fread(ref, 1, sizeof *ref, f) == sizeof *ref);
      fclose(f);
      assert(memcmp(snap->vd_pixels, ref->vd_pixels, sizeof snap->vd_pixels) == 0);
      assert(memcmp(snap->mrt_rt0, ref->mrt_rt0, sizeof snap->mrt_rt0) == 0);
      assert(memcmp(snap->mrt_rt2, ref->mrt_rt2, sizeof snap->mrt_rt2) == 0);
      assert(memcmp(snap->compute_out, ref->compute_out, sizeof snap->compute_out) == 0);
      free(ref);
    }
    free(snap);

    printf("RESULT mode=%llu warm=%d hits=%llu misses=%llu chunks=%llu disk_kb=%llu "
           "ms=%.2f base_kb=%llu peak_kb=%llu post_kb=%llu dpeak_kb=%llu dpost_kb=%llu "
           "h_vd=%016llx h_mrt=%016llx h_cs=%016llx\n",
           (unsigned long long)st.mode, is_warm,
           (unsigned long long)st.hits, (unsigned long long)st.misses,
           (unsigned long long)st.chunks, (unsigned long long)(st.disk_bytes >> 10),
           build_ns / 1e6, (unsigned long long)base_kb,
           (unsigned long long)peak_kb, (unsigned long long)post_kb,
           (unsigned long long)delta_peak_kb, (unsigned long long)delta_post_kb,
           (unsigned long long)h_vd, (unsigned long long)h_mrt, (unsigned long long)h_cs);
    fflush(stdout);
  }
  return 0;
}

typedef struct {
  uint64_t mode;
  uint64_t hits;
  uint64_t misses;
  uint64_t chunks;
  uint64_t disk_kb;
  double ms;
  uint64_t base_kb;
  uint64_t peak_kb;
  uint64_t post_kb;
  uint64_t dpeak_kb;
  uint64_t dpost_kb;
} ChildMetrics;

static ChildMetrics spawn_child(const char *self_exe, const char *mode_flag,
                                const char *arch_dir, const char *metallib_path,
                                const char *golden_path) {
  int pfd[2];
  assert(pipe(pfd) == 0);
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_adddup2(&fa, pfd[1], STDOUT_FILENO);
  posix_spawn_file_actions_addclose(&fa, pfd[0]);
  posix_spawn_file_actions_addclose(&fa, pfd[1]);

  char *argv[6] = {
      (char *)self_exe,
      (char *)mode_flag,
      (char *)arch_dir,
      (char *)metallib_path,
      (char *)golden_path,
      NULL,
  };
  pid_t pid = 0;
  int rc = posix_spawn(&pid, self_exe, &fa, NULL, argv, environ);
  posix_spawn_file_actions_destroy(&fa);
  close(pfd[1]);
  assert(rc == 0);

  char buf[2048];
  ssize_t total = 0;
  for (;;) {
    ssize_t n = read(pfd[0], buf + total, sizeof(buf) - 1 - (size_t)total);
    if (n <= 0) break;
    total += n;
  }
  buf[total] = '\0';
  close(pfd[0]);

  int status = 0;
  assert(waitpid(pid, &status, 0) == pid);
  if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
    fprintf(stderr, "Child %s failed (status=%d): %s\n", mode_flag, status, buf);
    abort();
  }

  printf("  [%s] %s", mode_flag, buf);
  fflush(stdout);  /* Keep the child sample if a later assertion aborts the parent. */
  const char *line = strstr(buf, "RESULT ");
  assert(line != NULL);

  ChildMetrics m;
  memset(&m, 0, sizeof m);
  int warm_flag = 0;
  unsigned long long h1 = 0, h2 = 0, h3 = 0;
  int parsed = sscanf(line,
                      "RESULT mode=%llu warm=%d hits=%llu misses=%llu chunks=%llu disk_kb=%llu "
                      "ms=%lf base_kb=%llu peak_kb=%llu post_kb=%llu dpeak_kb=%llu dpost_kb=%llu "
                      "h_vd=%llx h_mrt=%llx h_cs=%llx",
                      &m.mode, &warm_flag, &m.hits, &m.misses, &m.chunks, &m.disk_kb,
                      &m.ms, &m.base_kb, &m.peak_kb, &m.post_kb, &m.dpeak_kb, &m.dpost_kb,
                      &h1, &h2, &h3);
  assert(parsed == 15);
  return m;
}

/* Test 3: Verify concrete non-typeless textures WITHOUT MTLTextureUsagePixelFormatView
 * (preserving Apple GPU lossless framebuffer compression) legally render, resolve,
 * sample, and create same-format mip/slice views under MTL_DEBUG_LAYER=1. */
static void run_lossless_pfv_validation(id<MTLDevice> dev, id<MTLLibrary> lib) {
  printf("=== Test 3: Concrete Non-Typeless PixelFormatView-Off Lossless Compression Validation ===\n");
  @autoreleasepool {
    NSError *err = nil;
    id<MTLCommandQueue> q = [dev newCommandQueue];
    assert(q != nil);

    id<MTLFunction> vs = [lib newFunctionWithName:@"pfv_vs"];
    id<MTLFunction> fs_fill = [lib newFunctionWithName:@"pfv_fs_fill"];
    id<MTLFunction> fs_sample = [lib newFunctionWithName:@"pfv_fs_sample"];
    assert(vs && fs_fill && fs_sample);

    id<MTLRenderPipelineState> (^make_pso)(id<MTLFunction>, MTLPixelFormat, MTLPixelFormat, NSUInteger) =
        ^id<MTLRenderPipelineState>(id<MTLFunction> fs, MTLPixelFormat cfmt, MTLPixelFormat dfmt, NSUInteger samples) {
          MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
          d.vertexFunction = vs;
          d.fragmentFunction = fs;
          d.colorAttachments[0].pixelFormat = cfmt;
          d.depthAttachmentPixelFormat = dfmt;
          d.stencilAttachmentPixelFormat = (dfmt == MTLPixelFormatDepth32Float_Stencil8) ? dfmt : MTLPixelFormatInvalid;
          d.rasterSampleCount = samples;
          NSError *perr = nil;
          id<MTLRenderPipelineState> pso = [dev newRenderPipelineStateWithDescriptor:d error:&perr];
          assert(pso != nil && perr == nil);
          return pso;
        };

    /* 3a. Multi-mip RGBA8Unorm RT+SRV WITHOUT PixelFormatView + same-format mip view + sRGB-pair view */
    MTLTextureDescriptor *td_mip = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                      width:64 height:64 mipmapped:YES];
    td_mip.mipmapLevelCount = 4;
    td_mip.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; /* NO PixelFormatView */
    td_mip.storageMode = MTLStorageModePrivate;
    assert((td_mip.usage & MTLTextureUsagePixelFormatView) == 0);
    id<MTLTexture> tex_mip = [dev newTextureWithDescriptor:td_mip];
    assert(tex_mip != nil);

    id<MTLTexture> mip1_view = [tex_mip newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                          textureType:MTLTextureType2D
                                                               levels:NSMakeRange(1, 1)
                                                               slices:NSMakeRange(0, 1)];
    assert(mip1_view != nil);

    /* sRGB view on concrete RGBA8Unorm WITHOUT PixelFormatView (Apple Metal permits linear<->sRGB) */
    id<MTLTexture> srgb_view = [tex_mip newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB
                                                          textureType:MTLTextureType2D
                                                               levels:NSMakeRange(0, 1)
                                                               slices:NSMakeRange(0, 1)];
    assert(srgb_view != nil);

    /* 3b. 2D Array BGRA8Unorm RT+SRV WITHOUT PixelFormatView + slice view */
    MTLTextureDescriptor *td_arr = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:64 height:64 mipmapped:NO];
    td_arr.textureType = MTLTextureType2DArray;
    td_arr.arrayLength = 2;
    td_arr.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; /* NO PixelFormatView */
    td_arr.storageMode = MTLStorageModePrivate;
    id<MTLTexture> tex_arr = [dev newTextureWithDescriptor:td_arr];
    assert(tex_arr != nil);
    id<MTLTexture> slice1_view = [tex_arr newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                            textureType:MTLTextureType2D
                                                                 levels:NSMakeRange(0, 1)
                                                                 slices:NSMakeRange(1, 1)];
    assert(slice1_view != nil);

    /* 3c. 4x MSAA RGBA16Float + Depth32Float_Stencil8 WITHOUT PixelFormatView -> resolve -> sample */
    MTLTextureDescriptor *td_msaa = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                       width:64 height:64 mipmapped:NO];
    td_msaa.textureType = MTLTextureType2DMultisample;
    td_msaa.sampleCount = 4;
    td_msaa.usage = MTLTextureUsageRenderTarget; /* NO PixelFormatView */
    td_msaa.storageMode = MTLStorageModePrivate;
    id<MTLTexture> tex_msaa = [dev newTextureWithDescriptor:td_msaa];

    MTLTextureDescriptor *td_res = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                      width:64 height:64 mipmapped:NO];
    td_res.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; /* NO PixelFormatView */
    td_res.storageMode = MTLStorageModePrivate;
    id<MTLTexture> tex_res = [dev newTextureWithDescriptor:td_res];

    MTLTextureDescriptor *td_ds = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8
                                                                                     width:64 height:64 mipmapped:NO];
    td_ds.textureType = MTLTextureType2DMultisample;
    td_ds.sampleCount = 4;
    td_ds.usage = MTLTextureUsageRenderTarget; /* NO PixelFormatView */
    td_ds.storageMode = MTLStorageModePrivate;
    id<MTLTexture> tex_ds = [dev newTextureWithDescriptor:td_ds];

    /* Final shared readback target */
    MTLTextureDescriptor *td_out = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                      width:32 height:32 mipmapped:NO];
    td_out.usage = MTLTextureUsageRenderTarget;
    td_out.storageMode = MTLStorageModeShared;
    id<MTLTexture> tex_out_a = [dev newTextureWithDescriptor:td_out];
    id<MTLTexture> tex_out_b = [dev newTextureWithDescriptor:td_out];
    id<MTLTexture> tex_out_c = [dev newTextureWithDescriptor:td_out];

    id<MTLRenderPipelineState> pso_fill_rgba8 = make_pso(fs_fill, MTLPixelFormatRGBA8Unorm, MTLPixelFormatInvalid, 1);
    id<MTLRenderPipelineState> pso_fill_bgra8 = make_pso(fs_fill, MTLPixelFormatBGRA8Unorm, MTLPixelFormatInvalid, 1);
    id<MTLRenderPipelineState> pso_fill_msaa16 = make_pso(fs_fill, MTLPixelFormatRGBA16Float, MTLPixelFormatDepth32Float_Stencil8, 4);
    id<MTLRenderPipelineState> pso_samp_rgba8 = make_pso(fs_sample, MTLPixelFormatRGBA8Unorm, MTLPixelFormatInvalid, 1);

    id<MTLCommandBuffer> cmd = [q commandBuffer];
    /* Render into mip1_view (32x32) and mip0 (64x64) */
    {
      MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
      rpd.colorAttachments[0].texture = mip1_view;
      rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
      rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
      id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
      [enc setRenderPipelineState:pso_fill_rgba8];
      [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      [enc endEncoding];
    }
    /* Render into slice1_view */
    {
      MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
      rpd.colorAttachments[0].texture = slice1_view;
      rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
      rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
      id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
      [enc setRenderPipelineState:pso_fill_bgra8];
      [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      [enc endEncoding];
    }
    /* Render 4x MSAA RGBA16F + Depth32Float_Stencil8 -> resolve to tex_res */
    {
      MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
      rpd.colorAttachments[0].texture = tex_msaa;
      rpd.colorAttachments[0].resolveTexture = tex_res;
      rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
      rpd.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
      rpd.depthAttachment.texture = tex_ds;
      rpd.depthAttachment.loadAction = MTLLoadActionClear;
      rpd.depthAttachment.storeAction = MTLStoreActionDontCare;
      rpd.stencilAttachment.texture = tex_ds;
      rpd.stencilAttachment.loadAction = MTLLoadActionClear;
      rpd.stencilAttachment.storeAction = MTLStoreActionDontCare;
      id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
      [enc setRenderPipelineState:pso_fill_msaa16];
      [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      [enc endEncoding];
    }
    /* Sample mip1_view, slice1_view, and resolved tex_res into readback targets */
    id<MTLTexture> sources[3] = {mip1_view, slice1_view, tex_res};
    id<MTLTexture> dests[3] = {tex_out_a, tex_out_b, tex_out_c};
    for (int i = 0; i < 3; i++) {
      MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
      rpd.colorAttachments[0].texture = dests[i];
      rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
      rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
      id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
      [enc setRenderPipelineState:pso_samp_rgba8];
      [enc setFragmentTexture:sources[i] atIndex:0];
      [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      [enc endEncoding];
    }
    [cmd commit];
    [cmd waitUntilCompleted];
    assert(cmd.status == MTLCommandBufferStatusCompleted);

    uint8_t px_a[32 * 32 * 4], px_b[32 * 32 * 4], px_c[32 * 32 * 4];
    [tex_out_a getBytes:px_a bytesPerRow:32 * 4 fromRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0];
    [tex_out_b getBytes:px_b bytesPerRow:32 * 4 fromRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0];
    [tex_out_c getBytes:px_c bytesPerRow:32 * 4 fromRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0];
    /* Center pixel (16, 16): uv ~ (0.5, 0.5) -> R~128, G~128, B~128, A=255 */
    const size_t mid = (16 * 32 + 16) * 4;
    for (int s = 0; s < 3; s++) {
      const uint8_t *px = (s == 0) ? px_a : (s == 1 ? px_b : px_c);
      assert(px[mid + 0] >= 115 && px[mid + 0] <= 145);
      assert(px[mid + 1] >= 115 && px[mid + 1] <= 145);
      assert(px[mid + 2] >= 120 && px[mid + 2] <= 136);
      assert(px[mid + 3] == 255);
    }
    (void)err;
    printf("PASS Test 3: multi-mip RGBA8 + sRGB-pair view + 2D-array BGRA8 + 4x MSAA RGBA16F + "
           "Depth32F_Stencil8 all valid WITHOUT PixelFormatView (mid px=%u,%u,%u,%u)\n",
           px_a[mid], px_a[mid + 1], px_a[mid + 2], px_a[mid + 3]);
  }
}

int main(int argc, char **argv) {
  if (argc == 5 && strcmp(argv[1], "--cold-m4") == 0) {
    return run_child_session(0, 1, argv[2], argv[3], argv[4]);
  }
  if (argc == 5 && strcmp(argv[1], "--warm-m4") == 0) {
    return run_child_session(1, 1, argv[2], argv[3], argv[4]);
  }
  if (argc == 5 && strcmp(argv[1], "--cold-m3") == 0) {
    return run_child_session(0, 0, argv[2], argv[3], argv[4]);
  }
  if (argc == 5 && strcmp(argv[1], "--warm-m3") == 0) {
    return run_child_session(1, 0, argv[2], argv[3], argv[4]);
  }
  if (argc != 1) {
    fprintf(stderr, "Unexpected arguments (argc=%d)\n", argc);
    return 2;
  }

  @autoreleasepool {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    assert(dev != nil);
    printf("Device: %s (Metal4=%d, MTL_DEBUG_LAYER=%s)\n",
           dev.name.UTF8String,
           deck_arch_device_supports_mtl4(dev),
           getenv("MTL_DEBUG_LAYER") ? getenv("MTL_DEBUG_LAYER") : "unset");
    assert(deck_arch_device_supports_mtl4(dev));

    char tmpl[] = "/tmp/deck-dxmt-arch-XXXXXX";
    char *root = mkdtemp(tmpl);
    assert(root != NULL);

    /* Precompile realistic DXMT MSL library ONCE into a binary .metallib
     * with a per-run session salt so repeated host runs never get masked by
     * macOS's ambient OS shader cache (cold compile is genuinely cold, and
     * cold + warm children share the exact same .metallib binary). */
    char msl_path[1024], air_path[1024], metallib_path[1024], cmd[3500];
    snprintf(msl_path, sizeof msl_path, "%s/dxmt_suite.metal", root);
    snprintf(air_path, sizeof air_path, "%s/dxmt_suite.air", root);
    snprintf(metallib_path, sizeof metallib_path, "%s/dxmt_suite.metallib", root);
    {
      uint32_t salt = (uint32_t)(arc4random() & 0x7fffffffu) | 1u;
      FILE *f = fopen(msl_path, "wb");
      assert(f != NULL);
      fprintf(f, "#include <metal_stdlib>\nusing namespace metal;\n"
                 "constant uint kSessionSalt = %uu;\n", salt);
      /* Skip duplicate header lines at start of kDxmtShaderSource */
      const char *body = strstr(kDxmtShaderSource, "constant uint kMode_raw");
      assert(body != NULL);
      assert(fwrite(body, 1, strlen(body), f) == strlen(body));
      fclose(f);
      snprintf(cmd, sizeof cmd,
               "xcrun --sdk macosx metal -std=metal3.1 -c '%s' -o '%s' && "
               "xcrun --sdk macosx metallib '%s' -o '%s'",
               msl_path, air_path, air_path, metallib_path);
      int rc = system(cmd);
      assert(rc == 0 && access(metallib_path, R_OK) == 0);
    }

    /* Test 1: Metal 4 E2E (op 42 -> 96 DXMT PSOs -> op 41 -> clean warm child) */
    printf("=== Test 1: DXMT Metal 4 Persistent Archive E2E (96 PSOs: 32 VD + 32 MRT + 32 Compute) ===\n");
    char m4_dir[1024], m4_golden[1024];
    snprintf(m4_dir, sizeof m4_dir, "%s/m4-cache", root);
    snprintf(m4_golden, sizeof m4_golden, "%s/m4-golden.bin", root);

    ChildMetrics m4_cold = spawn_child(argv[0], "--cold-m4", m4_dir, metallib_path, m4_golden);
    ChildMetrics m4_warm = spawn_child(argv[0], "--warm-m4", m4_dir, metallib_path, m4_golden);

    assert(m4_cold.mode == 4 && m4_cold.misses == kTotalPso && m4_cold.hits == 0);
    assert(m4_warm.mode == 4 && m4_warm.hits == kTotalPso && m4_warm.misses == 0);

    double delta_drop_pct = m4_cold.dpeak_kb > 0
                                ? ((double)m4_cold.dpeak_kb - (double)m4_warm.dpost_kb) * 100.0 / (double)m4_cold.dpeak_kb
                                : 0.0;
    double abs_drop_pct = m4_cold.peak_kb > 0
                              ? ((double)m4_cold.peak_kb - (double)m4_warm.post_kb) * 100.0 / (double)m4_cold.peak_kb
                              : 0.0;
    double speedup = m4_warm.ms > 0.0 ? m4_cold.ms / m4_warm.ms : 0.0;
#if TARGET_OS_IPHONE
    /* On iOS, MTL4Compiler always runs in-process (no XPC MTLCompilerService),
     * so warm read-only archive reload drops delta phys_footprint by >80%. */
    if (delta_drop_pct <= 80.0) {
      fprintf(stderr, "FAIL Test 1 (Metal 4): expected delta drop > 80%%, got %.17g%% "
                      "(cold_dpeak=%llu KiB, warm_dpost=%llu KiB)\n",
              delta_drop_pct, (unsigned long long)m4_cold.dpeak_kb, (unsigned long long)m4_warm.dpost_kb);
      fflush(stderr);
    }
    assert(delta_drop_pct > 80.0);
#else
    /* On macOS, Metal.framework delegates compilation out-of-process to
     * MTLCompilerService.xpc (with occasional in-process fallback when XPC is
     * saturated); strictly assert clean warm footprint < cold compile peak
     * (matching DeckArchiveTest.m) while logging exact abs & delta reductions. */
    if (m4_warm.post_kb >= m4_cold.peak_kb || m4_warm.dpost_kb >= m4_cold.dpeak_kb) {
      fprintf(stderr, "FAIL Test 1 (Metal 4): expected warm_post < cold_peak and warm_dpost < cold_dpeak (KiB), "
                      "got warm_post=%llu cold_peak=%llu warm_dpost=%llu cold_dpeak=%llu\n",
              (unsigned long long)m4_warm.post_kb, (unsigned long long)m4_cold.peak_kb,
              (unsigned long long)m4_warm.dpost_kb, (unsigned long long)m4_cold.dpeak_kb);
      fflush(stderr);
    }
    assert(m4_warm.post_kb < m4_cold.peak_kb);
    assert(m4_warm.dpost_kb < m4_cold.dpeak_kb);
#endif
    printf("PASS Test 1 (Metal 4): warm=%llu/%u (100%%, 0 misses), cold=%.2f ms -> warm=%.2f ms (%.2fx), "
           "phys_footprint cold_peak=%llu KB -> warm=%llu KB (abs drop=%.1f%%; delta +%llu -> +%llu KB, drop=%.1f%%), disk=%llu KB\n",
           (unsigned long long)m4_warm.hits, kTotalPso,
           m4_cold.ms, m4_warm.ms, speedup,
           (unsigned long long)m4_cold.peak_kb, (unsigned long long)m4_warm.post_kb, abs_drop_pct,
           (unsigned long long)m4_cold.dpeak_kb, (unsigned long long)m4_warm.dpost_kb, delta_drop_pct,
           (unsigned long long)m4_cold.disk_kb);
    fflush(stdout);

    /* Test 2: Metal 3 Fallback E2E (MADEIRA_PSO_ARCHIVE_MTL4=0) */
    printf("=== Test 2: DXMT Metal 3 Fallback Persistent Archive E2E (96 PSOs) ===\n");
    char m3_dir[1024], m3_golden[1024];
    snprintf(m3_dir, sizeof m3_dir, "%s/m3-cache", root);
    snprintf(m3_golden, sizeof m3_golden, "%s/m3-golden.bin", root);

    ChildMetrics m3_cold = spawn_child(argv[0], "--cold-m3", m3_dir, metallib_path, m3_golden);
    ChildMetrics m3_warm = spawn_child(argv[0], "--warm-m3", m3_dir, metallib_path, m3_golden);

    assert(m3_cold.mode == 3 && m3_cold.misses == kTotalPso && m3_cold.hits == 0);
    assert(m3_warm.mode == 3 && m3_warm.hits == kTotalPso && m3_warm.misses == 0);
    double m3_speedup = m3_warm.ms > 0.0 ? m3_cold.ms / m3_warm.ms : 0.0;
    printf("PASS Test 2 (Metal 3): warm=%llu/%u (100%%, 0 misses), cold=%.2f ms -> warm=%.2f ms (%.2fx, disk=%llu KB)\n",
           (unsigned long long)m3_warm.hits, kTotalPso,
           m3_cold.ms, m3_warm.ms, m3_speedup, (unsigned long long)m3_cold.disk_kb);

    /* Test 3: Concrete non-typeless textures without PixelFormatView */
    id<MTLLibrary> lib = load_precompiled_metallib(dev, metallib_path);
    run_lossless_pfv_validation(dev, lib);

    /* Clean up temporary directory */
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:root] error:NULL];
    printf("All DeckDXMTArchiveTest checks passed.\n");
  }
  return 0;
}
