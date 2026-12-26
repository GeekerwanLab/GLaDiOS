/* SPDX-License-Identifier: GPL-3.0-only
 * Objective-C real-Metal correctness & AB/BA benchmark test for Wave 12
 * FrameGen optical flow TGSM kernel (fg_flow_tgsm vs fg_flow).
 *
 * Dynamically extracts `static const char *g_fg_msl = ...;` from a restored
 * `winemetal_unix.c` passed as argv[1] so the exact shipped MSL is compiled and
 * verified on the GPU.
 *
 * Usage:
 *   DeckFrameGenFlowTest <path-to-winemetal_unix.c> [--bench]
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint16_t f32_to_f16(float f) {
  _Float16 h = (_Float16)f;
  uint16_t u = 0;
  memcpy(&u, &h, sizeof(u));
  return u;
}

static float f16_to_f32(uint16_t u) {
  _Float16 h = 0;
  memcpy(&h, &u, sizeof(h));
  return (float)h;
}

static uint32_t rng_next(uint32_t *state) {
  uint32_t x = *state;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  *state = x;
  return x;
}

static float frand01(uint32_t *state) {
  return (float)(rng_next(state) & 0xffffffu) / (float)0x1000000u;
}

static int cmp_double(const void *a, const void *b) {
  double da = *(const double *)a;
  double db = *(const double *)b;
  if (da < db) return -1;
  if (da > db) return 1;
  return 0;
}

static int clamp_int(int v, int lo, int hi) {
  if (v < lo) return lo;
  if (v > hi) return hi;
  return v;
}

static NSString *extract_fg_msl(const char *path) {
  NSError *err = nil;
  NSString *src = [NSString stringWithContentsOfFile:[NSString stringWithUTF8String:path]
                                            encoding:NSUTF8StringEncoding
                                               error:&err];
  if (!src) {
    fprintf(stderr, "FAIL: cannot read %s: %s\n", path,
            err ? err.localizedDescription.UTF8String : "unknown");
    return nil;
  }
  const char *csrc = src.UTF8String;
  const char *marker = "static const char *g_fg_msl =";
  const char *p = strstr(csrc, marker);
  if (!p) {
    fprintf(stderr, "FAIL: marker '%s' not found in %s\n", marker, path);
    return nil;
  }
  p += strlen(marker);
  NSMutableString *out = [NSMutableString string];
  size_t lit_count = 0;
  for (;;) {
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (*p == ';') break;
    if (*p != '"') {
      fprintf(stderr, "FAIL: unexpected character '%c' while parsing g_fg_msl\n", *p);
      return nil;
    }
    p++;
    lit_count++;
    NSMutableData *buf = [NSMutableData data];
    while (*p && *p != '"') {
      char ch = *p++;
      if (ch == '\\') {
        char esc = *p++;
        switch (esc) {
          case 'n': ch = '\n'; break;
          case 'r': ch = '\r'; break;
          case 't': ch = '\t'; break;
          case '\\': ch = '\\'; break;
          case '"': ch = '"'; break;
          case '\'': ch = '\''; break;
          default:
            fprintf(stderr, "FAIL: unsupported escape \\%c in g_fg_msl\n", esc);
            return nil;
        }
      }
      [buf appendBytes:&ch length:1];
    }
    if (*p != '"') {
      fprintf(stderr, "FAIL: unterminated string literal in g_fg_msl\n");
      return nil;
    }
    p++;
    NSString *piece = [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding];
    if (!piece) {
      fprintf(stderr, "FAIL: invalid UTF-8 in g_fg_msl literal\n");
      return nil;
    }
    [out appendString:piece];
  }
  if (lit_count == 0 || out.length == 0) {
    fprintf(stderr, "FAIL: extracted empty g_fg_msl\n");
    return nil;
  }
  return out;
}

static void fill_scene(int w, int h, int scene, uint32_t seed, uint16_t *prev_u16, uint16_t *cur_u16) {
  uint32_t rng = seed;
  size_t n = (size_t)w * (size_t)h;
  if (scene == 0) {
    float *base = (float *)malloc(n * sizeof(float));
    if (!base) abort();
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        float v = 0.25f + 0.35f * (float)y / (float)h +
                  0.2f * sinf((float)x * 0.09f) * cosf((float)y * 0.07f);
        if (((x / 16) + (y / 16)) % 5 == 0) v += 0.25f;
        if (abs(x - w / 2) < 35 && abs(y - h / 2) < 25)
          v = 0.7f - 0.3f * sinf((float)x * 0.3f + (float)y * 0.2f);
        base[(size_t)y * (size_t)w + (size_t)x] = fminf(fmaxf(v, 0.0f), 1.0f);
      }
    }
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        size_t idx = (size_t)y * (size_t)w + (size_t)x;
        prev_u16[idx] = f32_to_f16(base[idx]);
        int fg = (abs(x - w / 2) < 35 && abs(y - h / 2) < 25);
        int dx = fg ? -2 : 3;
        int dy = fg ? 2 : -1;
        int sx = clamp_int(x + dx, 0, w - 1);
        int sy = clamp_int(y + dy, 0, h - 1);
        float nv = base[(size_t)sy * (size_t)w + (size_t)sx] + (frand01(&rng) - 0.5f) * 0.015f;
        cur_u16[idx] = f32_to_f16(fminf(fmaxf(nv, 0.0f), 1.0f));
      }
    }
    free(base);
  } else {
    for (size_t i = 0; i < n; i++) {
      prev_u16[i] = f32_to_f16(frand01(&rng));
      cur_u16[i] = f32_to_f16(frand01(&rng));
    }
  }
}

static double sad_fp64(const uint16_t *cur_u16, const uint16_t *prev_u16,
                       int w, int h, int px, int py, int dx, int dy) {
  double sad = 0.002 * (double)(abs(dx) + abs(dy));
  for (int oy = -2; oy <= 2; oy++) {
    for (int ox = -2; ox <= 2; ox++) {
      int ax = clamp_int(px + ox, 0, w - 1);
      int ay = clamp_int(py + oy, 0, h - 1);
      int bx = clamp_int(px + ox + dx, 0, w - 1);
      int by = clamp_int(py + oy + dy, 0, h - 1);
      double cv = (double)f16_to_f32(cur_u16[(size_t)ay * (size_t)w + (size_t)ax]);
      double pv = (double)f16_to_f32(prev_u16[(size_t)by * (size_t)w + (size_t)bx]);
      sad += fabs(cv - pv);
    }
  }
  return sad;
}

static double run_kernel_once(id<MTLCommandQueue> q,
                              id<MTLComputePipelineState> pso,
                              id<MTLTexture> tCur,
                              id<MTLTexture> tPrev,
                              id<MTLTexture> tOut,
                              int radius,
                              BOOL use_threadgroups) {
  NSUInteger w = tOut.width;
  NSUInteger h = tOut.height;
  id<MTLCommandBuffer> cb = [q commandBuffer];
  id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
  [enc setComputePipelineState:pso];
  [enc setTexture:tCur atIndex:0];
  [enc setTexture:tPrev atIndex:1];
  [enc setTexture:tOut atIndex:2];
  [enc setBytes:&radius length:sizeof(radius) atIndex:0];
  MTLSize tg = MTLSizeMake(8, 8, 1);
  if (use_threadgroups) {
    MTLSize grid = MTLSizeMake((w + 7) / 8, (h + 7) / 8, 1);
    [enc dispatchThreadgroups:grid threadsPerThreadgroup:tg];
  } else {
    [enc dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:tg];
  }
  [enc endEncoding];
  [cb commit];
  [cb waitUntilCompleted];
  if (cb.status != MTLCommandBufferStatusCompleted) {
    fprintf(stderr, "FAIL: command buffer failed: %s\n",
            cb.error ? cb.error.localizedDescription.UTF8String : "unknown");
    return -1.0;
  }
  return (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
}

static id<MTLTexture> make_tex(id<MTLDevice> dev, MTLPixelFormat fmt, int w, int h,
                               MTLTextureUsage usage) {
  MTLTextureDescriptor *d =
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                         width:(NSUInteger)w
                                                        height:(NSUInteger)h
                                                     mipmapped:NO];
  d.usage = usage;
  d.storageMode = MTLStorageModeShared;
  return [dev newTextureWithDescriptor:d];
}

static void fill_sentinel(id<MTLTexture> tex, int w, int h, uint32_t sentinel) {
  size_t n = (size_t)w * (size_t)h;
  uint32_t *buf = (uint32_t *)malloc(n * sizeof(uint32_t));
  if (!buf) abort();
  for (size_t i = 0; i < n; i++) buf[i] = sentinel;
  [tex replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)w, (NSUInteger)h)
         mipmapLevel:0
           withBytes:buf
         bytesPerRow:(NSUInteger)w * 4];
  free(buf);
}

static int verify_case(id<MTLDevice> dev, id<MTLCommandQueue> q,
                       id<MTLComputePipelineState> pso_ref,
                       id<MTLComputePipelineState> pso_tgsm,
                       int w, int h, int radius, int scene,
                       int *total_ties, int *total_pixels) {
  size_t n = (size_t)w * (size_t)h;
  uint16_t *prev_u16 = (uint16_t *)malloc(n * sizeof(uint16_t));
  uint16_t *cur_u16 = (uint16_t *)malloc(n * sizeof(uint16_t));
  uint16_t *ref_u16 = (uint16_t *)malloc(n * 2 * sizeof(uint16_t));
  uint16_t *new_u16 = (uint16_t *)malloc(n * 2 * sizeof(uint16_t));
  if (!prev_u16 || !cur_u16 || !ref_u16 || !new_u16) abort();

  fill_scene(w, h, scene, 0xCAFEBABEu ^ (uint32_t)(w * 73856093u) ^ (uint32_t)(h * 19349663u),
             prev_u16, cur_u16);

  id<MTLTexture> tPrev = make_tex(dev, MTLPixelFormatR16Float, w, h, MTLTextureUsageShaderRead);
  id<MTLTexture> tCur = make_tex(dev, MTLPixelFormatR16Float, w, h, MTLTextureUsageShaderRead);
  id<MTLTexture> tRef = make_tex(dev, MTLPixelFormatRG16Float, w, h,
                                 MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
  id<MTLTexture> tNew = make_tex(dev, MTLPixelFormatRG16Float, w, h,
                                 MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);

  [tPrev replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)w, (NSUInteger)h)
           mipmapLevel:0
             withBytes:prev_u16
           bytesPerRow:(NSUInteger)w * 2];
  [tCur replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)w, (NSUInteger)h)
          mipmapLevel:0
            withBytes:cur_u16
          bytesPerRow:(NSUInteger)w * 2];

  uint32_t sentinel = ((uint32_t)f32_to_f16(456.0f) << 16) | (uint32_t)f32_to_f16(-123.0f);
  fill_sentinel(tRef, w, h, sentinel);
  fill_sentinel(tNew, w, h, sentinel);

  double t0 = run_kernel_once(q, pso_ref, tCur, tPrev, tRef, radius, NO);
  double t1 = run_kernel_once(q, pso_tgsm, tCur, tPrev, tNew, radius, YES);
  if (t0 < 0.0 || t1 < 0.0) {
    free(prev_u16); free(cur_u16); free(ref_u16); free(new_u16);
    return 1;
  }

  [tRef getBytes:ref_u16
     bytesPerRow:(NSUInteger)w * 4
      fromRegion:MTLRegionMake2D(0, 0, (NSUInteger)w, (NSUInteger)h)
     mipmapLevel:0];
  [tNew getBytes:new_u16
     bytesPerRow:(NSUInteger)w * 4
      fromRegion:MTLRegionMake2D(0, 0, (NSUInteger)w, (NSUInteger)h)
     mipmapLevel:0];

  int diff = 0;
  int ties = 0;
  int fail = 0;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      size_t i = (size_t)y * (size_t)w + (size_t)x;
      uint32_t rw = 0, nw = 0;
      memcpy(&rw, &ref_u16[i * 2], sizeof(rw));
      memcpy(&nw, &new_u16[i * 2], sizeof(nw));
      if (rw == sentinel || nw == sentinel) {
        fprintf(stderr, "FAIL: sentinel unwritten at (%d,%d) size=%dx%d R=%d scene=%d\n",
                x, y, w, h, radius, scene);
        fail = 1;
        break;
      }
      if (rw != nw) {
        diff++;
        int rx = (int)f16_to_f32(ref_u16[i * 2]);
        int ry = (int)f16_to_f32(ref_u16[i * 2 + 1]);
        int nx = (int)f16_to_f32(new_u16[i * 2]);
        int ny = (int)f16_to_f32(new_u16[i * 2 + 1]);
        double s_ref = sad_fp64(cur_u16, prev_u16, w, h, x, y, rx, ry);
        double s_new = sad_fp64(cur_u16, prev_u16, w, h, x, y, nx, ny);
        if (s_ref == s_new) {
          ties++;
        } else {
          fprintf(stderr,
                  "FAIL: non-tie mismatch size=%dx%d R=%d scene=%d at (%d,%d): "
                  "ref=(%d,%d) fp64=%.15f vs new=(%d,%d) fp64=%.15f diff=%.3e\n",
                  w, h, radius, scene, x, y, rx, ry, s_ref, nx, ny, s_new, s_ref - s_new);
          fail = 1;
          break;
        }
      }
    }
    if (fail) break;
  }

  *total_ties += ties;
  *total_pixels += (int)n;
  if (!fail) {
    printf("  PASS %-8s R=%-2d %-6s  diff=%d (exact-FP64 ties=%d)\n",
           [NSString stringWithFormat:@"%dx%d", w, h].UTF8String,
           radius, scene == 0 ? "game" : "random", diff, ties);
  }

  free(prev_u16);
  free(cur_u16);
  free(ref_u16);
  free(new_u16);
  return fail;
}

static int verify_clamp(id<MTLDevice> dev, id<MTLCommandQueue> q,
                        id<MTLComputePipelineState> pso_tgsm,
                        int raw_r, int clamped_r) {
  const int w = 15, h = 17;
  size_t n = (size_t)w * (size_t)h;
  uint16_t *prev_u16 = (uint16_t *)malloc(n * sizeof(uint16_t));
  uint16_t *cur_u16 = (uint16_t *)malloc(n * sizeof(uint16_t));
  uint32_t *a_u32 = (uint32_t *)malloc(n * sizeof(uint32_t));
  uint32_t *b_u32 = (uint32_t *)malloc(n * sizeof(uint32_t));
  if (!prev_u16 || !cur_u16 || !a_u32 || !b_u32) abort();

  fill_scene(w, h, 1, 0x13579BDFu, prev_u16, cur_u16);
  id<MTLTexture> tPrev = make_tex(dev, MTLPixelFormatR16Float, w, h, MTLTextureUsageShaderRead);
  id<MTLTexture> tCur = make_tex(dev, MTLPixelFormatR16Float, w, h, MTLTextureUsageShaderRead);
  id<MTLTexture> tA = make_tex(dev, MTLPixelFormatRG16Float, w, h,
                               MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
  id<MTLTexture> tB = make_tex(dev, MTLPixelFormatRG16Float, w, h,
                               MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);

  [tPrev replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:prev_u16 bytesPerRow:w * 2];
  [tCur replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:cur_u16 bytesPerRow:w * 2];

  double ta = run_kernel_once(q, pso_tgsm, tCur, tPrev, tA, raw_r, YES);
  double tb = run_kernel_once(q, pso_tgsm, tCur, tPrev, tB, clamped_r, YES);
  int fail = (ta < 0.0 || tb < 0.0);
  if (!fail) {
    [tA getBytes:a_u32 bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    [tB getBytes:b_u32 bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    if (memcmp(a_u32, b_u32, n * sizeof(uint32_t)) != 0) {
      fprintf(stderr, "FAIL: clamp check raw_r=%d != clamped_r=%d\n", raw_r, clamped_r);
      fail = 1;
    } else {
      printf("  PASS clamp raw_r=%d == r=%d (bit-exact)\n", raw_r, clamped_r);
    }
  }
  free(prev_u16); free(cur_u16); free(a_u32); free(b_u32);
  return fail;
}

static void run_bench(id<MTLDevice> dev, id<MTLCommandQueue> q,
                      id<MTLComputePipelineState> pso_ref,
                      id<MTLComputePipelineState> pso_tgsm) {
  struct BenchCase { int w, h, radius; const char *label; };
  const struct BenchCase cases[] = {
    { 240, 135, 6,  "1080p(240x135) R=6 " },
    { 240, 135, 10, "1080p(240x135) R=10" },
    { 320, 180, 6,  "1440p(320x180) R=6 " },
    { 320, 180, 10, "1440p(320x180) R=10" },
  };
  enum { kWarmup = 4, kRounds = 21 };

  printf("\n=== AB/BA Benchmark (%d alternating rounds, device=%s) ===\n",
         kRounds, dev.name.UTF8String);
  for (size_t ci = 0; ci < sizeof(cases) / sizeof(cases[0]); ci++) {
    const struct BenchCase c = cases[ci];
    size_t n = (size_t)c.w * (size_t)c.h;
    uint16_t *prev_u16 = (uint16_t *)malloc(n * sizeof(uint16_t));
    uint16_t *cur_u16 = (uint16_t *)malloc(n * sizeof(uint16_t));
    if (!prev_u16 || !cur_u16) abort();
    fill_scene(c.w, c.h, 0, 0xCAFEBABEu, prev_u16, cur_u16);

    id<MTLTexture> tPrev = make_tex(dev, MTLPixelFormatR16Float, c.w, c.h, MTLTextureUsageShaderRead);
    id<MTLTexture> tCur = make_tex(dev, MTLPixelFormatR16Float, c.w, c.h, MTLTextureUsageShaderRead);
    id<MTLTexture> tOutA = make_tex(dev, MTLPixelFormatRG16Float, c.w, c.h,
                                    MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
    id<MTLTexture> tOutB = make_tex(dev, MTLPixelFormatRG16Float, c.w, c.h,
                                    MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
    [tPrev replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)c.w, (NSUInteger)c.h)
             mipmapLevel:0 withBytes:prev_u16 bytesPerRow:(NSUInteger)c.w * 2];
    [tCur replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)c.w, (NSUInteger)c.h)
            mipmapLevel:0 withBytes:cur_u16 bytesPerRow:(NSUInteger)c.w * 2];

    for (int i = 0; i < kWarmup; i++) @autoreleasepool {
      (void)run_kernel_once(q, pso_ref, tCur, tPrev, tOutA, c.radius, NO);
      (void)run_kernel_once(q, pso_tgsm, tCur, tPrev, tOutB, c.radius, YES);
    }

    double base_ms[kRounds];
    double tgsm_ms[kRounds];
    for (int r = 0; r < kRounds; r++) @autoreleasepool {
      if ((r & 1) == 0) {
        base_ms[r] = run_kernel_once(q, pso_ref, tCur, tPrev, tOutA, c.radius, NO);
        tgsm_ms[r] = run_kernel_once(q, pso_tgsm, tCur, tPrev, tOutB, c.radius, YES);
      } else {
        tgsm_ms[r] = run_kernel_once(q, pso_tgsm, tCur, tPrev, tOutB, c.radius, YES);
        base_ms[r] = run_kernel_once(q, pso_ref, tCur, tPrev, tOutA, c.radius, NO);
      }
    }
    qsort(base_ms, (size_t)kRounds, sizeof(double), cmp_double);
    qsort(tgsm_ms, (size_t)kRounds, sizeof(double), cmp_double);
    double bmed = base_ms[kRounds / 2];
    double tmed = tgsm_ms[kRounds / 2];
    printf("  %s  fg_flow=%.4f ms [%.4f..%.4f]  fg_flow_tgsm=%.4f ms [%.4f..%.4f]  speedup=%.2fx\n",
           c.label, bmed, base_ms[0], base_ms[kRounds - 1],
           tmed, tgsm_ms[0], tgsm_ms[kRounds - 1], bmed / tmed);
    free(prev_u16);
    free(cur_u16);
  }
}

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc < 2) {
      fprintf(stderr, "Usage: %s <path-to-winemetal_unix.c> [--bench]\n", argv[0]);
      return 2;
    }
    const char *src_path = argv[1];
    BOOL do_bench = NO;
    for (int i = 2; i < argc; i++) {
      if (strcmp(argv[i], "--bench") == 0) do_bench = YES;
      else {
        fprintf(stderr, "Unknown option: %s\n", argv[i]);
        return 2;
      }
    }

    NSString *msl = extract_fg_msl(src_path);
    if (!msl) return 1;

    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) {
      fprintf(stderr, "FAIL: no Metal device\n");
      return 1;
    }
    id<MTLCommandQueue> q = [dev newCommandQueue];
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:msl options:nil error:&err];
    if (!lib) {
      fprintf(stderr, "FAIL: MSL compile error: %s\n",
              err ? err.localizedDescription.UTF8String : "unknown");
      return 1;
    }

    id<MTLFunction> f_luma = [lib newFunctionWithName:@"fg_luma"];
    id<MTLFunction> f_flow = [lib newFunctionWithName:@"fg_flow"];
    id<MTLFunction> f_tgsm = [lib newFunctionWithName:@"fg_flow_tgsm"];
    id<MTLFunction> f_motion = [lib newFunctionWithName:@"fg_motion"];
    if (!f_luma || !f_flow || !f_tgsm || !f_motion) {
      fprintf(stderr, "FAIL: missing kernel (luma=%d flow=%d tgsm=%d motion=%d)\n",
              f_luma != nil, f_flow != nil, f_tgsm != nil, f_motion != nil);
      return 1;
    }

    id<MTLComputePipelineState> pso_ref = [dev newComputePipelineStateWithFunction:f_flow error:&err];
    if (!pso_ref) {
      fprintf(stderr, "FAIL: fg_flow PSO: %s\n", err ? err.localizedDescription.UTF8String : "?");
      return 1;
    }
    id<MTLComputePipelineState> pso_tgsm = [dev newComputePipelineStateWithFunction:f_tgsm error:&err];
    if (!pso_tgsm) {
      fprintf(stderr, "FAIL: fg_flow_tgsm PSO: %s\n", err ? err.localizedDescription.UTF8String : "?");
      return 1;
    }

    NSUInteger tgsm_bytes = pso_tgsm.staticThreadgroupMemoryLength;
    printf("Device: %s | fg_flow_tgsm staticTGSM=%lu B | maxTotalThreadsPerTG=%lu\n",
           dev.name.UTF8String, (unsigned long)tgsm_bytes,
           (unsigned long)pso_tgsm.maxTotalThreadsPerThreadgroup);
    if (tgsm_bytes > 4160) {
      fprintf(stderr, "FAIL: staticThreadgroupMemoryLength=%lu exceeds 4160 B budget\n",
              (unsigned long)tgsm_bytes);
      return 1;
    }
    if (pso_tgsm.maxTotalThreadsPerThreadgroup < 64) {
      fprintf(stderr, "FAIL: maxTotalThreadsPerThreadgroup=%lu < 64\n",
              (unsigned long)pso_tgsm.maxTotalThreadsPerThreadgroup);
      return 1;
    }

    int failures = 0;
    int total_ties = 0;
    int total_pixels = 0;
    const int sizes[][2] = {
      { 1, 1 },
      { 7, 5 },
      { 8, 8 },
      { 9, 9 },
      { 15, 17 },
      { 171, 96 },
      { 240, 135 },
      { 320, 180 },
    };
    const int radii[] = { 1, 6, 10, 16 };

    printf("=== Correctness Matrix (8 sizes x 4 radii x 2 scenes = 64 cases) ===\n");
    for (size_t si = 0; si < sizeof(sizes) / sizeof(sizes[0]); si++) {
      for (size_t ri = 0; ri < sizeof(radii) / sizeof(radii[0]); ri++) {
        for (int scene = 0; scene < 2; scene++) {
          failures += verify_case(dev, q, pso_ref, pso_tgsm,
                                  sizes[si][0], sizes[si][1], radii[ri], scene,
                                  &total_ties, &total_pixels);
        }
      }
    }

    printf("=== Defensive Radius Clamp Checks ===\n");
    failures += verify_clamp(dev, q, pso_tgsm, 0, 1);
    failures += verify_clamp(dev, q, pso_tgsm, -5, 1);
    failures += verify_clamp(dev, q, pso_tgsm, 32, 16);

    if (failures != 0) {
      fprintf(stderr, "FAILED: %d case(s) failed\n", failures);
      return 1;
    }
    printf("ALL CORRECTNESS CHECKS PASSED (%d pixels, %d exact-FP64 tie(s))\n",
           total_pixels, total_ties);

    if (do_bench) {
      run_bench(dev, q, pso_ref, pso_tgsm);
    }
  }
  return 0;
}
