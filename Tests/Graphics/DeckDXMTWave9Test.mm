/* SPDX-License-Identifier: GPL-3.0-only
 * Objective-C++ real-Metal GPU + concurrency regression & benchmark tests for
 * GLaDiOS Wave 9 DXMT changes (OptDXMTWave9.patch):
 *   (a) P0 X32_Stencil8 readback fix: cs_copy_to_buffer_d32s8 & d24s8 must
 *       read stencil from .x (not .y) with identity-swizzled X32_Stencil8 view.
 *   (b) P1 Threadgroup upgrades for clear_texture_2d/2d_array/3d,
 *       cs_clear_texture2d*, depth-stencil readback, and cs_downscale_dilated_mv:
 *       bit-exact parity against {8,4,1} across odd unaligned extents + M5 Max
 *       cold-DRAM median speedup measurement.
 *   (c) P2 DynamicBuffer::trimAll policy & lock-ordering stress test:
 *       real MTLBuffer backing, Normal/Warn/Critical/Terminal retention tiers,
 *       hard invariant (never evict will_free_at > coherent_seq_id), lock-free
 *       buffer release outside both registry and instance locks, and concurrent
 *       register/recycle/allocate/trimAll/unregister under ASan + UBSan.
 *
 * Build & run (macOS with Apple Silicon GPU):
 *   clang++ -std=c++20 -ObjC++ -fobjc-arc -O2 -g \
 *     -fsanitize=address,undefined -fno-omit-frame-pointer \
 *     -framework Metal -framework Foundation \
 *     Tests/Graphics/DeckDXMTWave9Test.mm -o /tmp/DeckDXMTWave9Test
 *   MTL_DEBUG_LAYER=1 /tmp/DeckDXMTWave9Test <path-to-patched-dxmt_command.metal>
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <algorithm>
#include <atomic>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <mutex>
#include <random>
#include <string>
#include <thread>
#include <vector>

#ifdef DXMT_OPT_POLICY_PATH
#include DXMT_OPT_POLICY_PATH
#else
#include "../../Runtime/Graphics/DeckDXMTOptPolicy.hpp"
#endif

namespace {

using namespace dxmt::opt;

struct LinearTextureDesc {
  uint32_t bytes_per_row;
  uint32_t bytes_per_image;
};

struct PackedD32S8X24 {
  float depth;
  uint8_t stencil;
  uint8_t unused[3];
};

struct ClearFloatMetadata {
  float value[4];
  uint32_t offset[2];
  uint32_t size[2];
};

struct ClearUintMetadata {
  uint32_t value[4];
  uint32_t offset[2];
  uint32_t size[2];
};

struct DownscaleMVDesc {
  float scale_x;
  float scale_y;
};

static id<MTLComputePipelineState> makePSO(id<MTLDevice> dev, id<MTLLibrary> lib, NSString *name) {
  id<MTLFunction> fn = [lib newFunctionWithName:name];
  if (!fn) {
    fprintf(stderr, "FATAL: missing Metal kernel '%s'\n", name.UTF8String);
    abort();
  }
  NSError *err = nil;
  id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithFunction:fn error:&err];
  if (!pso) {
    fprintf(stderr, "FATAL: failed to create PSO '%s': %s\n",
            name.UTF8String, err.localizedDescription.UTF8String);
    abort();
  }
  return pso;
}

static bool envUsesLegacyClearTG32(const char *raw) {
  return raw != nullptr && std::strcmp(raw, "32") == 0;
}

static MTLSize clearTG2D(bool legacy) {
  return legacy ? MTLSizeMake(8, 4, 1) : MTLSizeMake(16, 16, 1);
}

static MTLSize clearTG2DArray(bool legacy) {
  return legacy ? MTLSizeMake(8, 4, 1) : MTLSizeMake(16, 8, 1);
}

static MTLSize clearTG3D(bool legacy) {
  return legacy ? MTLSizeMake(8, 4, 1) : MTLSizeMake(8, 4, 4);
}

// ============================================================================
// (a) X32_Stencil8 readback test (both d32s8 and d24s8 kernels)
// ============================================================================
static void testX32Stencil8Readback(id<MTLDevice> dev, id<MTLCommandQueue> q, id<MTLLibrary> lib) {
  id<MTLComputePipelineState> pso_d32s8 = makePSO(dev, lib, @"cs_copy_to_buffer_d32s8");
  id<MTLComputePipelineState> pso_d24s8 = makePSO(dev, lib, @"cs_copy_to_buffer_d24s8");

  constexpr double kClearDepth = 0.375;
  constexpr uint32_t kClearStencil = 0x5Au;
  constexpr uint32_t kSubStencil = 0xA5u;
  constexpr NSUInteger kW = 127;
  constexpr NSUInteger kH = 113;
  constexpr NSUInteger kRectX = 17, kRectY = 29, kRectW = 13, kRectH = 11;

  MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8
                                                                                width:kW
                                                                               height:kH
                                                                            mipmapped:NO];
  td.storageMode = MTLStorageModePrivate;
  td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
  id<MTLTexture> ds = [dev newTextureWithDescriptor:td];
  assert(ds != nil);

  // Create depth view and unswizzled X32_Stencil8 view (matching dxmt_command.cpp:431).
  id<MTLTexture> depth_view = [ds newTextureViewWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8];
  id<MTLTexture> stencil_view = [ds newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8];
  assert(depth_view != nil && stencil_view != nil);

  // Clear whole texture to (0.375, 0x5A), then overwrite a sub-rect with stencil 0xA5.
  {
    id<MTLCommandBuffer> cb = [q commandBuffer];
    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.depthAttachment.texture = ds;
    rpd.depthAttachment.loadAction = MTLLoadActionClear;
    rpd.depthAttachment.storeAction = MTLStoreActionStore;
    rpd.depthAttachment.clearDepth = kClearDepth;
    rpd.stencilAttachment.texture = ds;
    rpd.stencilAttachment.loadAction = MTLLoadActionClear;
    rpd.stencilAttachment.storeAction = MTLStoreActionStore;
    rpd.stencilAttachment.clearStencil = kClearStencil;
    id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
    [re endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
  }
  {
    // Compile trivial inline render shader to stamp kSubStencil inside the scissor rect.
    NSString *src =
        @"#include <metal_stdlib>\n"
         "using namespace metal;\n"
         "vertex float4 vs_tri(uint id [[vertex_id]]) {\n"
         "  float2 p = float2((id == 1) ? 3.0 : -1.0, (id == 2) ? 3.0 : -1.0);\n"
         "  return float4(p, 0.375, 1.0);\n"
         "}\n"
         "fragment void fs_noop() {}\n";
    NSError *err = nil;
    id<MTLLibrary> rlib = [dev newLibraryWithSource:src options:nil error:&err];
    assert(rlib != nil);
    MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor alloc] init];
    pd.vertexFunction = [rlib newFunctionWithName:@"vs_tri"];
    pd.fragmentFunction = [rlib newFunctionWithName:@"fs_noop"];
    pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
    pd.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
    id<MTLRenderPipelineState> rpso = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
    assert(rpso != nil);
    MTLDepthStencilDescriptor *dsd = [[MTLDepthStencilDescriptor alloc] init];
    dsd.depthWriteEnabled = NO;
    dsd.depthCompareFunction = MTLCompareFunctionAlways;
    MTLStencilDescriptor *sd = [[MTLStencilDescriptor alloc] init];
    sd.stencilCompareFunction = MTLCompareFunctionAlways;
    sd.depthStencilPassOperation = MTLStencilOperationReplace;
    sd.readMask = 0;
    sd.writeMask = 0xFF;
    dsd.frontFaceStencil = sd;
    dsd.backFaceStencil = sd;
    id<MTLDepthStencilState> dss = [dev newDepthStencilStateWithDescriptor:dsd];

    id<MTLCommandBuffer> cb = [q commandBuffer];
    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.depthAttachment.texture = ds;
    rpd.depthAttachment.loadAction = MTLLoadActionLoad;
    rpd.depthAttachment.storeAction = MTLStoreActionStore;
    rpd.stencilAttachment.texture = ds;
    rpd.stencilAttachment.loadAction = MTLLoadActionLoad;
    rpd.stencilAttachment.storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
    [re setRenderPipelineState:rpso];
    [re setDepthStencilState:dss];
    [re setStencilReferenceValue:kSubStencil];
    MTLScissorRect sc = {kRectX, kRectY, kRectW, kRectH};
    [re setScissorRect:sc];
    [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [re endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
  }

  for (int tg_mode = 0; tg_mode < 2; ++tg_mode) {
    MTLSize tg = (tg_mode == 0) ? MTLSizeMake(8, 4, 1) : MTLSizeMake(16, 8, 1);

    // d32s8 readback
    {
      const uint32_t row_bytes = uint32_t(kW * sizeof(PackedD32S8X24));
      id<MTLBuffer> out = [dev newBufferWithLength:row_bytes * kH options:MTLResourceStorageModeShared];
      std::memset(out.contents, 0xCC, out.length);
      LinearTextureDesc desc{row_bytes, row_bytes * uint32_t(kH)};

      id<MTLCommandBuffer> cb = [q commandBuffer];
      id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
      [ce setComputePipelineState:pso_d32s8];
      [ce setTexture:depth_view atIndex:0];
      [ce setTexture:stencil_view atIndex:1];
      [ce setBuffer:out offset:0 atIndex:0];
      [ce setBytes:&desc length:sizeof(desc) atIndex:1];
      [ce dispatchThreads:MTLSizeMake(kW, kH, 1) threadsPerThreadgroup:tg];
      [ce endEncoding];
      [cb commit];
      [cb waitUntilCompleted];

      const auto *ptr = static_cast<const uint8_t *>(out.contents);
      for (NSUInteger y = 0; y < kH; ++y) {
        for (NSUInteger x = 0; x < kW; ++x) {
          PackedD32S8X24 p;
          std::memcpy(&p, ptr + y * row_bytes + x * sizeof(p), sizeof(p));
          const bool in_rect = (x >= kRectX && x < kRectX + kRectW && y >= kRectY && y < kRectY + kRectH);
          const uint8_t exp_s = in_rect ? uint8_t(kSubStencil) : uint8_t(kClearStencil);
          if (std::fabs(p.depth - float(kClearDepth)) > 1e-6f || p.stencil != exp_s ||
              p.unused[0] != 0 || p.unused[1] != 0 || p.unused[2] != 0) {
            fprintf(stderr, "FAIL d32s8 tg={%lu,%lu,%lu} at (%lu,%lu): depth=%f stencil=0x%02x (expected 0x%02x)\n",
                    (unsigned long)tg.width, (unsigned long)tg.height, (unsigned long)tg.depth,
                    (unsigned long)x, (unsigned long)y, p.depth, p.stencil, exp_s);
            abort();
          }
        }
      }
    }

    // d24s8 readback
    {
      const uint32_t row_bytes = uint32_t(kW * sizeof(uint32_t));
      id<MTLBuffer> out = [dev newBufferWithLength:row_bytes * kH options:MTLResourceStorageModeShared];
      std::memset(out.contents, 0xCC, out.length);
      LinearTextureDesc desc{row_bytes, row_bytes * uint32_t(kH)};

      id<MTLCommandBuffer> cb = [q commandBuffer];
      id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
      [ce setComputePipelineState:pso_d24s8];
      [ce setTexture:depth_view atIndex:0];
      [ce setTexture:stencil_view atIndex:1];
      [ce setBuffer:out offset:0 atIndex:0];
      [ce setBytes:&desc length:sizeof(desc) atIndex:1];
      [ce dispatchThreads:MTLSizeMake(kW, kH, 1) threadsPerThreadgroup:tg];
      [ce endEncoding];
      [cb commit];
      [cb waitUntilCompleted];

      const int exp_d24 = int(0xffffff * float(kClearDepth));
      const auto *ptr = static_cast<const uint8_t *>(out.contents);
      for (NSUInteger y = 0; y < kH; ++y) {
        for (NSUInteger x = 0; x < kW; ++x) {
          uint32_t v;
          std::memcpy(&v, ptr + y * row_bytes + x * sizeof(v), sizeof(v));
          const bool in_rect = (x >= kRectX && x < kRectX + kRectW && y >= kRectY && y < kRectY + kRectH);
          const uint32_t exp_s = in_rect ? kSubStencil : kClearStencil;
          const uint32_t got_s = v >> 24;
          const int got_d24 = int(v & 0xffffff);
          if (got_s != exp_s || std::abs(got_d24 - exp_d24) > 1) {
            fprintf(stderr, "FAIL d24s8 tg={%lu,%lu,%lu} at (%lu,%lu): d24=%d stencil=0x%02x (expected 0x%02x)\n",
                    (unsigned long)tg.width, (unsigned long)tg.height, (unsigned long)tg.depth,
                    (unsigned long)x, (unsigned long)y, got_d24, got_s, exp_s);
            abort();
          }
        }
      }
    }
  }

  printf("[PASS] X32_Stencil8 readback: d32s8 & d24s8 verified exact (bg=0x%02X, rect=0x%02X, %lux%lu) for {8,4,1} & {16,8,1}\n",
         kClearStencil, kSubStencil, (unsigned long)kW, (unsigned long)kH);
}

// ============================================================================
// (b) Clear kernel odd-size parity & M5 Max cold-DRAM benchmark
// ============================================================================
static std::vector<uint8_t> readbackTexture(id<MTLDevice> dev, id<MTLCommandQueue> q, id<MTLTexture> tex,
                                            NSUInteger bpp, NSUInteger depth_or_slices, bool is_array) {
  const NSUInteger w = tex.width, h = tex.height;
  const NSUInteger row_bytes = w * bpp;
  const NSUInteger slice_bytes = row_bytes * h;
  const NSUInteger total_bytes = slice_bytes * depth_or_slices;
  id<MTLBuffer> buf = [dev newBufferWithLength:total_bytes options:MTLResourceStorageModeShared];
  id<MTLCommandBuffer> cb = [q commandBuffer];
  id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
  for (NSUInteger z = 0; z < depth_or_slices; ++z) {
    MTLOrigin origin = is_array ? MTLOriginMake(0, 0, 0) : MTLOriginMake(0, 0, z);
    NSUInteger slice = is_array ? z : 0;
    [be copyFromTexture:tex
            sourceSlice:slice
            sourceLevel:0
           sourceOrigin:origin
             sourceSize:MTLSizeMake(w, h, 1)
               toBuffer:buf
      destinationOffset:z * slice_bytes
 destinationBytesPerRow:row_bytes
destinationBytesPerImage:slice_bytes];
  }
  [be endEncoding];
  [cb commit];
  [cb waitUntilCompleted];
  std::vector<uint8_t> out(total_bytes);
  std::memcpy(out.data(), buf.contents, total_bytes);
  return out;
}

static void fillTextureWithSentinel(id<MTLDevice> dev, id<MTLCommandQueue> q, id<MTLTexture> tex,
                                    const uint8_t *pixel, NSUInteger bpp, NSUInteger depth_or_slices, bool is_array) {
  const NSUInteger w = tex.width, h = tex.height;
  const NSUInteger row_bytes = w * bpp;
  const NSUInteger slice_bytes = row_bytes * h;
  const NSUInteger total_bytes = slice_bytes * depth_or_slices;
  id<MTLBuffer> buf = [dev newBufferWithLength:total_bytes options:MTLResourceStorageModeShared];
  uint8_t *dst = static_cast<uint8_t *>(buf.contents);
  for (NSUInteger i = 0; i < w * h * depth_or_slices; ++i) {
    std::memcpy(dst + i * bpp, pixel, bpp);
  }
  id<MTLCommandBuffer> cb = [q commandBuffer];
  id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
  for (NSUInteger z = 0; z < depth_or_slices; ++z) {
    MTLOrigin origin = is_array ? MTLOriginMake(0, 0, 0) : MTLOriginMake(0, 0, z);
    NSUInteger slice = is_array ? z : 0;
    [be copyFromBuffer:buf
          sourceOffset:z * slice_bytes
     sourceBytesPerRow:row_bytes
   sourceBytesPerImage:slice_bytes
            sourceSize:MTLSizeMake(w, h, 1)
             toTexture:tex
      destinationSlice:slice
      destinationLevel:0
     destinationOrigin:origin];
  }
  [be endEncoding];
  [cb commit];
  [cb waitUntilCompleted];
}

static void dispatchClearPairAndCompare(
    id<MTLDevice> dev, id<MTLCommandQueue> q, id<MTLComputePipelineState> pso,
    id<MTLTexture> tex_ref, id<MTLTexture> tex_opt,
    const void *args, size_t args_len, MTLSize grid,
    MTLSize tg_ref, MTLSize tg_opt,
    NSUInteger bpp, NSUInteger zcount, bool is_array,
    const uint8_t *sentinel, const char *label
) {
  fillTextureWithSentinel(dev, q, tex_ref, sentinel, bpp, zcount, is_array);
  fillTextureWithSentinel(dev, q, tex_opt, sentinel, bpp, zcount, is_array);

  for (int pass = 0; pass < 2; ++pass) {
    id<MTLTexture> dst = (pass == 0) ? tex_ref : tex_opt;
    MTLSize tg = (pass == 0) ? tg_ref : tg_opt;
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
    [ce setComputePipelineState:pso];
    [ce setTexture:dst atIndex:0];
    [ce setBytes:args length:args_len atIndex:1];
    [ce dispatchThreads:grid threadsPerThreadgroup:tg];
    [ce endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
  }

  auto ref_bytes = readbackTexture(dev, q, tex_ref, bpp, zcount, is_array);
  auto opt_bytes = readbackTexture(dev, q, tex_opt, bpp, zcount, is_array);
  if (ref_bytes != opt_bytes) {
    fprintf(stderr, "FAIL parity mismatch for %s\n", label);
    abort();
  }
}

static void testClearOddParityAndMVScale(id<MTLDevice> dev, id<MTLCommandQueue> q, id<MTLLibrary> lib) {
  // Verify fallback env helper semantics.
  assert(!envUsesLegacyClearTG32(nullptr));
  assert(!envUsesLegacyClearTG32(""));
  assert(!envUsesLegacyClearTG32("0"));
  assert(!envUsesLegacyClearTG32("1"));
  assert(envUsesLegacyClearTG32("32"));
  assert(clearTG2D(true).width == 8 && clearTG2D(true).height == 4 && clearTG2D(true).depth == 1);
  assert(clearTG2D(false).width == 16 && clearTG2D(false).height == 16 && clearTG2D(false).depth == 1);
  assert(clearTG2DArray(false).width == 16 && clearTG2DArray(false).height == 8 && clearTG2DArray(false).depth == 1);
  assert(clearTG3D(false).width == 8 && clearTG3D(false).height == 4 && clearTG3D(false).depth == 4);

  const uint8_t sent_rgba8[4] = {0x11, 0x22, 0x33, 0x44};
  const uint32_t sent_rgba32u[4] = {0xDEAD0001u, 0xDEAD0002u, 0xDEAD0003u, 0xDEAD0004u};
  const float clr_f[4] = {0.25f, 0.50f, 0.75f, 1.0f};
  const uint32_t clr_u[4] = {0x12345678u, 0x9ABCDEF0u, 0x13579BDFu, 0x2468ACE0u};
  const uint8_t exp_rgba8[4] = {64, 128, 191, 255};

  auto make2D = [&](MTLPixelFormat fmt, NSUInteger w, NSUInteger h) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:w height:h mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
    return [dev newTextureWithDescriptor:d];
  };
  auto make2DArray = [&](MTLPixelFormat fmt, NSUInteger w, NSUInteger h, NSUInteger slices) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:w height:h mipmapped:NO];
    d.textureType = MTLTextureType2DArray;
    d.arrayLength = slices;
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
    return [dev newTextureWithDescriptor:d];
  };
  auto make3D = [&](MTLPixelFormat fmt, NSUInteger w, NSUInteger h, NSUInteger dep) {
    MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
    d.textureType = MTLTextureType3D;
    d.pixelFormat = fmt;
    d.width = w;
    d.height = h;
    d.depth = dep;
    d.mipmapLevelCount = 1;
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
    return [dev newTextureWithDescriptor:d];
  };

  // 2D edge + odd sizes (clear_texture_2d_float / uint)
  id<MTLComputePipelineState> pso_2d_f = makePSO(dev, lib, @"clear_texture_2d_float");
  id<MTLComputePipelineState> pso_2d_u = makePSO(dev, lib, @"clear_texture_2d_uint");
  const NSUInteger dims2d[][2] = {{127, 113}, {1, 1}, {17, 1}, {1, 17}};
  for (const auto &dim : dims2d) {
    id<MTLTexture> rf = make2D(MTLPixelFormatRGBA8Unorm, dim[0], dim[1]);
    id<MTLTexture> of = make2D(MTLPixelFormatRGBA8Unorm, dim[0], dim[1]);
    dispatchClearPairAndCompare(dev, q, pso_2d_f, rf, of, clr_f, sizeof(clr_f),
                                MTLSizeMake(dim[0], dim[1], 1),
                                clearTG2D(true), clearTG2D(false), 4, 1, false,
                                sent_rgba8, "clear_texture_2d_float");
    auto out_f = readbackTexture(dev, q, of, 4, 1, false);
    for (size_t i = 0; i < dim[0] * dim[1]; ++i) {
      for (int c = 0; c < 4; ++c)
        assert(std::abs(int(out_f[i * 4 + c]) - int(exp_rgba8[c])) <= 1);
    }

    id<MTLTexture> ru = make2D(MTLPixelFormatRGBA32Uint, dim[0], dim[1]);
    id<MTLTexture> ou = make2D(MTLPixelFormatRGBA32Uint, dim[0], dim[1]);
    dispatchClearPairAndCompare(dev, q, pso_2d_u, ru, ou, clr_u, sizeof(clr_u),
                                MTLSizeMake(dim[0], dim[1], 1),
                                clearTG2D(true), clearTG2D(false), 16, 1, false,
                                reinterpret_cast<const uint8_t *>(sent_rgba32u),
                                "clear_texture_2d_uint");
    auto out_u = readbackTexture(dev, q, ou, 16, 1, false);
    for (size_t i = 0; i < dim[0] * dim[1]; ++i) {
      assert(std::memcmp(out_u.data() + i * 16, clr_u, 16) == 0);
    }
  }

  // cs_clear_texture2d_float / uint (full + offset sub-rect on 127x113)
  {
    id<MTLComputePipelineState> pso_cs2d_f = makePSO(dev, lib, @"cs_clear_texture2d_float");
    id<MTLComputePipelineState> pso_cs2d_u = makePSO(dev, lib, @"cs_clear_texture2d_uint");
    id<MTLTexture> rf = make2D(MTLPixelFormatRGBA8Unorm, 127, 113);
    id<MTLTexture> of = make2D(MTLPixelFormatRGBA8Unorm, 127, 113);
    ClearFloatMetadata mf{{clr_f[0], clr_f[1], clr_f[2], clr_f[3]}, {7, 5}, {93, 71}};
    dispatchClearPairAndCompare(dev, q, pso_cs2d_f, rf, of, &mf, sizeof(mf),
                                MTLSizeMake(93, 71, 1),
                                clearTG2D(true), clearTG2D(false), 4, 1, false,
                                sent_rgba8, "cs_clear_texture2d_float subrect");
    auto out_f = readbackTexture(dev, q, of, 4, 1, false);
    for (NSUInteger y = 0; y < 113; ++y) {
      for (NSUInteger x = 0; x < 127; ++x) {
        const uint8_t *px = out_f.data() + (y * 127 + x) * 4;
        const bool inside = (x >= 7 && x < 100 && y >= 5 && y < 76);
        if (inside) {
          for (int c = 0; c < 4; ++c)
            assert(std::abs(int(px[c]) - int(exp_rgba8[c])) <= 1);
        } else {
          assert(std::memcmp(px, sent_rgba8, 4) == 0);
        }
      }
    }

    id<MTLTexture> ru = make2D(MTLPixelFormatRGBA32Uint, 127, 113);
    id<MTLTexture> ou = make2D(MTLPixelFormatRGBA32Uint, 127, 113);
    ClearUintMetadata mu{{clr_u[0], clr_u[1], clr_u[2], clr_u[3]}, {7, 5}, {93, 71}};
    dispatchClearPairAndCompare(dev, q, pso_cs2d_u, ru, ou, &mu, sizeof(mu),
                                MTLSizeMake(93, 71, 1),
                                clearTG2D(true), clearTG2D(false), 16, 1, false,
                                reinterpret_cast<const uint8_t *>(sent_rgba32u),
                                "cs_clear_texture2d_uint subrect");
  }

  // 2DArray odd size 127x113x5 (both clear_texture_2d_array_* and cs_clear_texture2d_array_*)
  {
    id<MTLComputePipelineState> pso_a_f = makePSO(dev, lib, @"clear_texture_2d_array_float");
    id<MTLComputePipelineState> pso_a_u = makePSO(dev, lib, @"clear_texture_2d_array_uint");
    id<MTLComputePipelineState> pso_csa_f = makePSO(dev, lib, @"cs_clear_texture2d_array_float");
    id<MTLComputePipelineState> pso_csa_u = makePSO(dev, lib, @"cs_clear_texture2d_array_uint");

    id<MTLTexture> rf = make2DArray(MTLPixelFormatRGBA8Unorm, 127, 113, 5);
    id<MTLTexture> of = make2DArray(MTLPixelFormatRGBA8Unorm, 127, 113, 5);
    dispatchClearPairAndCompare(dev, q, pso_a_f, rf, of, clr_f, sizeof(clr_f),
                                MTLSizeMake(127, 113, 5),
                                clearTG2DArray(true), clearTG2DArray(false), 4, 5, true,
                                sent_rgba8, "clear_texture_2d_array_float 127x113x5");

    id<MTLTexture> ru = make2DArray(MTLPixelFormatRGBA32Uint, 127, 113, 5);
    id<MTLTexture> ou = make2DArray(MTLPixelFormatRGBA32Uint, 127, 113, 5);
    dispatchClearPairAndCompare(dev, q, pso_a_u, ru, ou, clr_u, sizeof(clr_u),
                                MTLSizeMake(127, 113, 5),
                                clearTG2DArray(true), clearTG2DArray(false), 16, 5, true,
                                reinterpret_cast<const uint8_t *>(sent_rgba32u),
                                "clear_texture_2d_array_uint 127x113x5");
    auto out_u = readbackTexture(dev, q, ou, 16, 5, true);
    for (size_t i = 0; i < 127 * 113 * 5; ++i)
      assert(std::memcmp(out_u.data() + i * 16, clr_u, 16) == 0);

    ClearFloatMetadata mf{{clr_f[0], clr_f[1], clr_f[2], clr_f[3]}, {3, 11}, {97, 83}};
    dispatchClearPairAndCompare(dev, q, pso_csa_f, rf, of, &mf, sizeof(mf),
                                MTLSizeMake(97, 83, 5),
                                clearTG2DArray(true), clearTG2DArray(false), 4, 5, true,
                                sent_rgba8, "cs_clear_texture2d_array_float subrect");
    ClearUintMetadata mu{{clr_u[0], clr_u[1], clr_u[2], clr_u[3]}, {3, 11}, {97, 83}};
    dispatchClearPairAndCompare(dev, q, pso_csa_u, ru, ou, &mu, sizeof(mu),
                                MTLSizeMake(97, 83, 5),
                                clearTG2DArray(true), clearTG2DArray(false), 16, 5, true,
                                reinterpret_cast<const uint8_t *>(sent_rgba32u),
                                "cs_clear_texture2d_array_uint subrect");
  }

  // 3D odd size 63x65x33 (float + uint)
  {
    id<MTLComputePipelineState> pso_3d_f = makePSO(dev, lib, @"clear_texture_3d_float");
    id<MTLComputePipelineState> pso_3d_u = makePSO(dev, lib, @"clear_texture_3d_uint");
    id<MTLTexture> rf = make3D(MTLPixelFormatRGBA8Unorm, 63, 65, 33);
    id<MTLTexture> of = make3D(MTLPixelFormatRGBA8Unorm, 63, 65, 33);
    dispatchClearPairAndCompare(dev, q, pso_3d_f, rf, of, clr_f, sizeof(clr_f),
                                MTLSizeMake(63, 65, 33),
                                clearTG3D(true), clearTG3D(false), 4, 33, false,
                                sent_rgba8, "clear_texture_3d_float 63x65x33");
    auto out_f = readbackTexture(dev, q, of, 4, 33, false);
    for (size_t i = 0; i < 63 * 65 * 33; ++i) {
      for (int c = 0; c < 4; ++c)
        assert(std::abs(int(out_f[i * 4 + c]) - int(exp_rgba8[c])) <= 1);
    }

    id<MTLTexture> ru = make3D(MTLPixelFormatRGBA32Uint, 63, 65, 33);
    id<MTLTexture> ou = make3D(MTLPixelFormatRGBA32Uint, 63, 65, 33);
    dispatchClearPairAndCompare(dev, q, pso_3d_u, ru, ou, clr_u, sizeof(clr_u),
                                MTLSizeMake(63, 65, 33),
                                clearTG3D(true), clearTG3D(false), 16, 33, false,
                                reinterpret_cast<const uint8_t *>(sent_rgba32u),
                                "clear_texture_3d_uint 63x65x33");
    auto out_u = readbackTexture(dev, q, ou, 16, 33, false);
    for (size_t i = 0; i < 63 * 65 * 33; ++i)
      assert(std::memcmp(out_u.data() + i * 16, clr_u, 16) == 0);
  }

  // cs_downscale_dilated_mv odd size 127x113 -> 63x57
  {
    id<MTLComputePipelineState> pso_mv = makePSO(dev, lib, @"cs_downscale_dilated_mv");
    id<MTLTexture> src = make2D(MTLPixelFormatRG16Float, 127, 113);
    id<MTLTexture> dst_ref = make2D(MTLPixelFormatRGBA16Float, 63, 57);
    id<MTLTexture> dst_opt = make2D(MTLPixelFormatRGBA16Float, 63, 57);
    const uint8_t mv_seed[4] = {0x00, 0x3C, 0x00, 0xC0}; // (1.0h, -2.0h)
    fillTextureWithSentinel(dev, q, src, mv_seed, 4, 1, false);
    DownscaleMVDesc mv_desc{2.0f, 3.0f};
    for (int pass = 0; pass < 2; ++pass) {
      id<MTLCommandBuffer> cb = [q commandBuffer];
      id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
      [ce setComputePipelineState:pso_mv];
      [ce setTexture:src atIndex:0];
      [ce setTexture:(pass == 0 ? dst_ref : dst_opt) atIndex:1];
      [ce setBytes:&mv_desc length:sizeof(mv_desc) atIndex:0];
      [ce dispatchThreads:MTLSizeMake(63, 57, 1)
    threadsPerThreadgroup:(pass == 0 ? clearTG2DArray(true) : clearTG2DArray(false))];
      [ce endEncoding];
      [cb commit];
      [cb waitUntilCompleted];
    }
    auto ref_mv = readbackTexture(dev, q, dst_ref, 8, 1, false);
    auto opt_mv = readbackTexture(dev, q, dst_opt, 8, 1, false);
    assert(ref_mv == opt_mv);
  }

  printf("[PASS] Clear & MV kernels: bit-exact parity across odd sizes (127x113, 127x113x5, 63x65x33, edges)\n");
}

static double benchMedianMs(id<MTLCommandQueue> q, id<MTLComputePipelineState> pso,
                            NSArray<id<MTLTexture>> *ring, const void *args, size_t args_len,
                            MTLSize grid, MTLSize tg, int warmup = 8, int iters = 40) {
  const NSUInteger n = ring.count;
  for (int i = 0; i < warmup; ++i) {
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
    [ce setComputePipelineState:pso];
    [ce setTexture:ring[i % n] atIndex:0];
    [ce setBytes:args length:args_len atIndex:1];
    [ce dispatchThreads:grid threadsPerThreadgroup:tg];
    [ce endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
  }
  std::vector<double> samples;
  samples.reserve(iters);
  for (int i = 0; i < iters; ++i) {
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
    [ce setComputePipelineState:pso];
    [ce setTexture:ring[i % n] atIndex:0];
    [ce setBytes:args length:args_len atIndex:1];
    [ce dispatchThreads:grid threadsPerThreadgroup:tg];
    [ce endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.GPUEndTime > cb.GPUStartTime)
      samples.push_back((cb.GPUEndTime - cb.GPUStartTime) * 1000.0);
  }
  assert(!samples.empty());
  std::sort(samples.begin(), samples.end());
  return samples[samples.size() / 2];
}

static void benchmarkClearSpeedups(id<MTLDevice> dev, id<MTLCommandQueue> q, id<MTLLibrary> lib) {
  const float clr_f[4] = {0.1f, 0.2f, 0.3f, 1.0f};
  id<MTLComputePipelineState> pso_2d = makePSO(dev, lib, @"clear_texture_2d_float");
  id<MTLComputePipelineState> pso_arr = makePSO(dev, lib, @"clear_texture_2d_array_float");
  id<MTLComputePipelineState> pso_3d = makePSO(dev, lib, @"clear_texture_3d_float");

  printf("\n[BENCH] %s (cold-DRAM ring, median GPU time over 40 iters):\n", dev.name.UTF8String);

  // 2D 2560x1440 RGBA8 (8 textures ~118 MB)
  {
    NSMutableArray<id<MTLTexture>> *ring = [NSMutableArray array];
    for (int i = 0; i < 8; ++i) {
      MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                   width:2560 height:1440 mipmapped:NO];
      d.storageMode = MTLStorageModePrivate;
      d.usage = MTLTextureUsageShaderWrite;
      [ring addObject:[dev newTextureWithDescriptor:d]];
    }
    double t32 = benchMedianMs(q, pso_2d, ring, clr_f, sizeof(clr_f), MTLSizeMake(2560, 1440, 1), clearTG2D(true));
    double t256 = benchMedianMs(q, pso_2d, ring, clr_f, sizeof(clr_f), MTLSizeMake(2560, 1440, 1), clearTG2D(false));
    printf("  2D      2560x1440 RGBA8   (8x): {8,4,1}=%.4f ms  {16,16,1}=%.4f ms  speedup=%.2fx\n", t32, t256, t32 / t256);
  }
  // 2D 1920x1080 RGBA8 (12 textures ~99 MB)
  {
    NSMutableArray<id<MTLTexture>> *ring = [NSMutableArray array];
    for (int i = 0; i < 12; ++i) {
      MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                   width:1920 height:1080 mipmapped:NO];
      d.storageMode = MTLStorageModePrivate;
      d.usage = MTLTextureUsageShaderWrite;
      [ring addObject:[dev newTextureWithDescriptor:d]];
    }
    double t32 = benchMedianMs(q, pso_2d, ring, clr_f, sizeof(clr_f), MTLSizeMake(1920, 1080, 1), clearTG2D(true));
    double t256 = benchMedianMs(q, pso_2d, ring, clr_f, sizeof(clr_f), MTLSizeMake(1920, 1080, 1), clearTG2D(false));
    printf("  2D      1920x1080 RGBA8  (12x): {8,4,1}=%.4f ms  {16,16,1}=%.4f ms  speedup=%.2fx\n", t32, t256, t32 / t256);
  }
  // 2DArray 1024x1024x8 RGBA16F (2 textures ~128 MB)
  {
    NSMutableArray<id<MTLTexture>> *ring = [NSMutableArray array];
    for (int i = 0; i < 2; ++i) {
      MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                   width:1024 height:1024 mipmapped:NO];
      d.textureType = MTLTextureType2DArray;
      d.arrayLength = 8;
      d.storageMode = MTLStorageModePrivate;
      d.usage = MTLTextureUsageShaderWrite;
      [ring addObject:[dev newTextureWithDescriptor:d]];
    }
    double t32 = benchMedianMs(q, pso_arr, ring, clr_f, sizeof(clr_f), MTLSizeMake(1024, 1024, 8), clearTG2DArray(true));
    double t128 = benchMedianMs(q, pso_arr, ring, clr_f, sizeof(clr_f), MTLSizeMake(1024, 1024, 8), clearTG2DArray(false));
    printf("  2DArray 1024x1024x8 F16   (2x): {8,4,1}=%.4f ms  {16,8,1} =%.4f ms  speedup=%.2fx\n", t32, t128, t32 / t128);
  }
  // 3D 128x128x128 RGBA16F (4 textures ~64 MB)
  {
    NSMutableArray<id<MTLTexture>> *ring = [NSMutableArray array];
    for (int i = 0; i < 4; ++i) {
      MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
      d.textureType = MTLTextureType3D;
      d.pixelFormat = MTLPixelFormatRGBA16Float;
      d.width = 128;
      d.height = 128;
      d.depth = 128;
      d.mipmapLevelCount = 1;
      d.storageMode = MTLStorageModePrivate;
      d.usage = MTLTextureUsageShaderWrite;
      [ring addObject:[dev newTextureWithDescriptor:d]];
    }
    double t32 = benchMedianMs(q, pso_3d, ring, clr_f, sizeof(clr_f), MTLSizeMake(128, 128, 128), clearTG3D(true));
    double t128 = benchMedianMs(q, pso_3d, ring, clr_f, sizeof(clr_f), MTLSizeMake(128, 128, 128), clearTG3D(false));
    printf("  3D      128x128x128 F16   (4x): {8,4,1}=%.4f ms  {8,4,4}  =%.4f ms  speedup=%.2fx\n", t32, t128, t32 / t128);
  }
}

// ============================================================================
// (c) DynamicBuffer::trimAll lock-order, pressure-tier & concurrency test
// ============================================================================
thread_local int g_held_lock_depth = 0;
std::atomic<uint64_t> g_in_flight_evictions{0};
std::atomic<uint64_t> g_locked_releases{0};
std::atomic<uint64_t> g_total_releases{0};
std::atomic<uint64_t> g_coherent_global{0};

struct TrackedAlloc {
  id<MTLBuffer> buf = nil;
  uint64_t wfa = 0;
  bool evicted_by_trim = false;
  uint64_t trim_coherent = 0;
  std::atomic<uint32_t> rc{1};

  explicit TrackedAlloc(id<MTLDevice> dev, uint64_t seq)
      : buf([dev newBufferWithLength:256 options:MTLResourceStorageModeShared]), wfa(seq) {}

  ~TrackedAlloc() {
    g_total_releases.fetch_add(1, std::memory_order_relaxed);
    if (evicted_by_trim) {
      if (g_held_lock_depth != 0)
        g_locked_releases.fetch_add(1, std::memory_order_relaxed);
      if (wfa > trim_coherent)
        g_in_flight_evictions.fetch_add(1, std::memory_order_relaxed);
    }
    buf = nil;
  }
};

struct AllocRef {
  TrackedAlloc *p = nullptr;
  AllocRef() = default;
  explicit AllocRef(TrackedAlloc *ptr) : p(ptr) {}
  AllocRef(const AllocRef &) = delete;
  AllocRef &operator=(const AllocRef &) = delete;
  AllocRef(AllocRef &&o) noexcept : p(o.p) { o.p = nullptr; }
  AllocRef &operator=(AllocRef &&o) noexcept {
    if (this != &o) {
      reset();
      p = o.p;
      o.p = nullptr;
    }
    return *this;
  }
  ~AllocRef() { reset(); }
  void reset() {
    if (p) {
      if (p->rc.fetch_sub(1, std::memory_order_release) == 1) {
        std::atomic_thread_fence(std::memory_order_acquire);
        delete p;
      }
      p = nullptr;
    }
  }
};

struct MockDynBuf;
std::mutex g_reg_mutex;
std::vector<MockDynBuf *> g_reg;
std::atomic<uint8_t> g_pressure{0};

static void setMockPressureTier(MemoryPressureTier t) {
  g_pressure.store(static_cast<uint8_t>(t), std::memory_order_relaxed);
}

static MemoryPressureTier currentMockPressureTier() {
  return ClampMemoryPressureTier(g_pressure.load(std::memory_order_relaxed));
}

struct MockDynBuf {
  struct Entry {
    AllocRef alloc;
    uint64_t will_free_at;
  };
  std::mutex mutex_;
  std::deque<Entry> fifo;
  uint32_t keep_override = 0;

  explicit MockDynBuf(uint32_t ov = 0) : keep_override(ov) {
    std::lock_guard<std::mutex> lk(g_reg_mutex);
    g_reg.push_back(this);
  }
  ~MockDynBuf() {
    std::lock_guard<std::mutex> lk(g_reg_mutex);
    auto it = std::find(g_reg.begin(), g_reg.end(), this);
    if (it != g_reg.end()) {
      *it = g_reg.back();
      g_reg.pop_back();
    }
  }

  void recycle(uint64_t seq, AllocRef &&a) {
    std::lock_guard<std::mutex> lk(mutex_);
    fifo.push_back(Entry{std::move(a), seq});
  }

  size_t trimLocked(uint64_t coherent, MemoryPressureTier tier, std::vector<AllocRef> &out) {
    const uint32_t ov = (tier == MemoryPressureTier::Normal) ? keep_override : 0u;
    const size_t keep = ov ? size_t(ov) : DynamicBufferTrimKeepForPressure(tier);
    const size_t drop = ComputeDynamicTrimCount(
        fifo.size(), keep, [&](size_t idx) { return fifo[idx].will_free_at; }, coherent);
    if (drop > 0) {
      out.reserve(out.size() + drop);
      for (size_t i = 0; i < drop; ++i) {
        AllocRef a = std::move(fifo.front().alloc);
        a.p->evicted_by_trim = true;
        a.p->trim_coherent = coherent;
        out.push_back(std::move(a));
        fifo.pop_front();
      }
    }
    return drop;
  }

  static size_t trimAll(uint64_t coherent, MemoryPressureTier tier) {
    std::vector<AllocRef> release_outside;
    size_t dropped = 0;
    {
      std::lock_guard<std::mutex> rlk(g_reg_mutex);
      ++g_held_lock_depth;
      for (MockDynBuf *b : g_reg) {
        std::lock_guard<std::mutex> lk(b->mutex_);
        ++g_held_lock_depth;
        dropped += b->trimLocked(coherent, tier, release_outside);
        --g_held_lock_depth;
      }
      --g_held_lock_depth;
    }
    // Release MTLBuffers strictly outside both registry and instance locks.
    assert(g_held_lock_depth == 0);
    release_outside.clear();
    return dropped;
  }
};

static void testDynamicBufferTrimAll(id<MTLDevice> dev) {
  g_in_flight_evictions = 0;
  g_locked_releases = 0;
  g_total_releases = 0;
  g_coherent_global = 0;

  // 0) Pressure tier clamping check
  setMockPressureTier(MemoryPressureTier::Normal);
  assert(currentMockPressureTier() == MemoryPressureTier::Normal);
  setMockPressureTier(MemoryPressureTier::Warn);
  assert(currentMockPressureTier() == MemoryPressureTier::Warn);
  g_pressure.store(99, std::memory_order_relaxed);
  assert(currentMockPressureTier() == MemoryPressureTier::Terminal);
  setMockPressureTier(MemoryPressureTier::Normal);

  // 1) Deterministic policy & hard in-flight safety checks
  {
    MockDynBuf buf(128); // DXMT_DYN_KEEP=128 override under Normal
    for (uint64_t s = 1; s <= 100; ++s)
      buf.recycle(s, AllocRef(new TrackedAlloc(dev, s)));       // eligible when coherent=100
    for (uint64_t s = 101; s <= 120; ++s)
      buf.recycle(s, AllocRef(new TrackedAlloc(dev, s)));       // in-flight when coherent=100

    g_coherent_global.store(100, std::memory_order_release);
    assert(MockDynBuf::trimAll(100, MemoryPressureTier::Normal) == 0);    // keep_override=128
    assert(buf.fifo.size() == 120);

    // Warn ignores override and keeps 8 eligible entries -> drops 92 eligible, 0 in-flight.
    assert(MockDynBuf::trimAll(100, MemoryPressureTier::Warn) == 92);
    assert(buf.fifo.size() == 28);
    assert(buf.fifo.front().will_free_at == 93);

    // Critical keeps 0 eligible entries -> drops remaining 8 eligible, NEVER touches 101..120!
    assert(MockDynBuf::trimAll(100, MemoryPressureTier::Critical) == 8);
    assert(buf.fifo.size() == 20);
    assert(buf.fifo.front().will_free_at == 101);

    // Terminal with same coherent drops 0.
    assert(MockDynBuf::trimAll(100, MemoryPressureTier::Terminal) == 0);
    assert(buf.fifo.size() == 20);

    // Advance coherent past remaining buffers before destructor frees them.
    g_coherent_global.store(200, std::memory_order_release);
  }
  assert(g_in_flight_evictions.load() == 0);
  assert(g_locked_releases.load() == 0);

  // 2) Concurrent register/recycle/trimAll/unregister stress test
  {
    g_coherent_global.store(0, std::memory_order_release);
    std::atomic<bool> stop{false};
    std::atomic<uint64_t> next_seq{1};
    std::atomic<uint64_t> total_trimmed{0};

    std::vector<std::thread> workers;
    // 6 lifecycle workers creating, recycling (mix eligible + in-flight), and destroying MockDynBufs.
    for (int t = 0; t < 6; ++t) {
      workers.emplace_back([&, t] {
        std::mt19937 rng(0xC0DEC0DEu + t);
        for (int iter = 0; iter < 40; ++iter) {
          auto *b = new MockDynBuf((iter % 3 == 0) ? 16 : 0);
          uint64_t base = g_coherent_global.load(std::memory_order_acquire);
          // Push ordered non-decreasing will_free_at: some <= base, some > base.
          for (int k = 0; k < 20; ++k) {
            uint64_t wfa = (base > 10 ? base - 10 : 0) + uint64_t(k);
            b->recycle(wfa, AllocRef(new TrackedAlloc(dev, wfa)));
          }
          if ((rng() & 1u) == 0) {
            uint64_t cur = g_coherent_global.load(std::memory_order_acquire);
            std::vector<AllocRef> rel;
            {
              std::lock_guard<std::mutex> lk(b->mutex_);
              ++g_held_lock_depth;
              b->trimLocked(cur, MemoryPressureTier::Warn, rel);
              --g_held_lock_depth;
            }
            rel.clear();
          }
          delete b;
          next_seq.fetch_add(1, std::memory_order_relaxed);
        }
      });
    }
    // 3 trimmer threads firing trimAll across tiers concurrently.
    for (int t = 0; t < 3; ++t) {
      workers.emplace_back([&, t] {
        uint64_t local_drop = 0;
        while (!stop.load(std::memory_order_acquire)) {
          uint64_t c = g_coherent_global.load(std::memory_order_acquire);
          auto tier = static_cast<MemoryPressureTier>((t + int(c)) % 4);
          local_drop += MockDynBuf::trimAll(c, tier);
          std::this_thread::yield();
        }
        total_trimmed.fetch_add(local_drop, std::memory_order_relaxed);
      });
    }

    // Advance coherent slowly while lifecycle workers run.
    for (int step = 0; step < 30; ++step) {
      g_coherent_global.fetch_add(2, std::memory_order_release);
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    for (int t = 0; t < 6; ++t)
      workers[t].join();
    stop.store(true, std::memory_order_release);
    for (size_t t = 6; t < workers.size(); ++t)
      workers[t].join();

    g_coherent_global.store(1'000'000, std::memory_order_release);
    assert(g_reg.empty());
    assert(g_in_flight_evictions.load() == 0);
    assert(g_locked_releases.load() == 0);
    printf("[PASS] DynamicBuffer::trimAll: pressure tiers + lock-free release + 9-thread stress (trimmed=%llu, releases=%llu, in_flight_evictions=0, locked_releases=0)\n",
           (unsigned long long)total_trimmed.load(),
           (unsigned long long)g_total_releases.load());
  }
}

} // namespace

int main(int argc, char **argv) {
  @autoreleasepool {
    const char *metal_path = (argc > 1) ? argv[1] : std::getenv("DXMT_COMMAND_METAL_PATH");
    if (!metal_path || !metal_path[0]) {
      fprintf(stderr, "Usage: %s <path-to-dxmt_command.metal>\n", argv[0]);
      return 2;
    }

    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) {
      fprintf(stderr, "FATAL: no Metal device available\n");
      return 1;
    }
    id<MTLCommandQueue> q = [dev newCommandQueue];
    assert(q != nil);

    NSError *err = nil;
    NSString *src = [NSString stringWithContentsOfFile:[NSString stringWithUTF8String:metal_path]
                                              encoding:NSUTF8StringEncoding
                                                 error:&err];
    if (!src) {
      fprintf(stderr, "FATAL: cannot read %s: %s\n", metal_path, err.localizedDescription.UTF8String);
      return 1;
    }
    MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
    opts.languageVersion = MTLLanguageVersion3_1;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:opts error:&err];
    if (!lib) {
      fprintf(stderr, "FATAL: failed to compile %s: %s\n", metal_path, err.localizedDescription.UTF8String);
      return 1;
    }

    printf("Device: %s (maxTotalThreadsPerThreadgroup=%lu)\n",
           dev.name.UTF8String, (unsigned long)dev.maxThreadsPerThreadgroup.width);

    testX32Stencil8Readback(dev, q, lib);
    testClearOddParityAndMVScale(dev, q, lib);
    testDynamicBufferTrimAll(dev);
    benchmarkClearSpeedups(dev, q, lib);

    printf("\nALL DeckDXMTWave9Test CHECKS PASSED!\n");
  }
  return 0;
}
