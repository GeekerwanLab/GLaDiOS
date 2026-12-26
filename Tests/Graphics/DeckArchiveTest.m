// SPDX-License-Identifier: GPL-3.0-only
// Real-GPU (Apple Silicon) + sanitizer verification for:
//   1. Metal 4 chunked MTL4Archive cold compile -> disk flush -> destroy -> read-only warm hit
//      + phys_footprint drop + real GPU execution under MTL_DEBUG_LAYER=1
//   2. Metal 3 MTLBinaryArchive fallback path (cold -> flush -> warm hit + GPU verify)
//   3. Concurrent multi-thread lookup/insert + MTL4Compiler rotation + disk-cap stop-write/preserve-read
//      + MadeiraCtl ops 40..43
//   4. Extracted madeira_d3d12.c g_libshare bounded LRU + pressure-tiered shrinkage + unlock-before-release
//      (enable via -DDECK_WITH_LIBSHARE -I<dir-with-libshare_extracted.h>, or -DDECK_LIBSHARE_ONLY for TSan)
//   5. Default chunk=128 non-blocking async chunk-boundary latency, MadeiraCtl op 41 drain,
//      __weak serializer/compiler dealloc, clean warm child 192/192 hit, and backpressure/TSan stress

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <assert.h>
#include <dirent.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <os/lock.h>
#include <pthread.h>
#include <spawn.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

#ifndef DECK_LIBSHARE_ONLY
#include "DeckPipelineArchive.h"
#endif

/* ============================================================================
 * Test 4: Extracted madeira_d3d12.c g_libshare bounded LRU + pressure + TSan
 * ============================================================================ */
#if defined(DECK_WITH_LIBSHARE) || defined(DECK_LIBSHARE_ONLY)

typedef int32_t LONG;
typedef int64_t LONG64;
typedef uint64_t UINT64;
typedef uint32_t UINT;
typedef size_t SIZE_T;
typedef uintptr_t obj_handle_t;

typedef pthread_rwlock_t SRWLOCK;
#define SRWLOCK_INIT PTHREAD_RWLOCK_INITIALIZER

static _Thread_local int g_tls_libshare_lock_depth = 0;

static inline void AcquireSRWLockShared(SRWLOCK *lk) {
  int rc = pthread_rwlock_rdlock(lk);
  assert(rc == 0);
  g_tls_libshare_lock_depth++;
}
static inline void ReleaseSRWLockShared(SRWLOCK *lk) {
  assert(g_tls_libshare_lock_depth > 0);
  g_tls_libshare_lock_depth--;
  int rc = pthread_rwlock_unlock(lk);
  assert(rc == 0);
}
static inline void AcquireSRWLockExclusive(SRWLOCK *lk) {
  int rc = pthread_rwlock_wrlock(lk);
  assert(rc == 0);
  g_tls_libshare_lock_depth++;
}
static inline void ReleaseSRWLockExclusive(SRWLOCK *lk) {
  assert(g_tls_libshare_lock_depth > 0);
  g_tls_libshare_lock_depth--;
  int rc = pthread_rwlock_unlock(lk);
  assert(rc == 0);
}

#define InterlockedIncrement(p) __atomic_add_fetch((p), 1, __ATOMIC_SEQ_CST)
#define d3d12_log(...) \
  do {                 \
  } while (0)

static int mad_cfg_int_pe(const char *key, int def) {
  (void)key;
  return def;
}

static LONG g_lzh_check, g_lzh_first, g_lzh_writes;

struct fake_mtl_obj {
  _Atomic int refs;
  _Atomic int freed;
  uint32_t tag;
  uint32_t kind; /* 1=lib, 2=fn */
};

static _Atomic uint64_t g_fake_total_releases;
static _Atomic uint64_t g_fake_total_retains;
static _Atomic uint64_t g_fake_live_objects;

static obj_handle_t fake_obj_create(uint32_t tag, uint32_t kind) {
  struct fake_mtl_obj *o = (struct fake_mtl_obj *)calloc(1, sizeof *o);
  assert(o != NULL);
  atomic_store_explicit(&o->refs, 1, memory_order_relaxed);
  atomic_store_explicit(&o->freed, 0, memory_order_relaxed);
  o->tag = tag;
  o->kind = kind;
  atomic_fetch_add_explicit(&g_fake_live_objects, 1, memory_order_relaxed);
  return (obj_handle_t)o;
}

static void NSObject_retain(obj_handle_t obj) {
  struct fake_mtl_obj *o = (struct fake_mtl_obj *)obj;
  assert(o != NULL);
  assert(atomic_load_explicit(&o->freed, memory_order_acquire) == 0);
  int prev = atomic_fetch_add_explicit(&o->refs, 1, memory_order_acq_rel);
  assert(prev >= 1);
  atomic_fetch_add_explicit(&g_fake_total_retains, 1, memory_order_relaxed);
}

static void NSObject_release(obj_handle_t obj) {
  struct fake_mtl_obj *o = (struct fake_mtl_obj *)obj;
  assert(o != NULL);
  /* Hard invariant: NEVER release an ObjC/Metal object while holding g_libshare_lock! */
  assert(g_tls_libshare_lock_depth == 0);
  assert(atomic_load_explicit(&o->freed, memory_order_acquire) == 0);
  int prev = atomic_fetch_sub_explicit(&o->refs, 1, memory_order_acq_rel);
  assert(prev >= 1);
  atomic_fetch_add_explicit(&g_fake_total_releases, 1, memory_order_relaxed);
  if (prev == 1) {
    atomic_store_explicit(&o->freed, 1, memory_order_release);
    atomic_fetch_sub_explicit(&g_fake_live_objects, 1, memory_order_relaxed);
    free(o);
  }
}

#define MAD_LIBSHARE_CUSTOM_HOOKS 1
static _Atomic size_t g_test_libshare_max = 2048;
static _Atomic int g_test_pressure_level = 0;

static SIZE_T mad_libshare_base_max(void) {
  return (SIZE_T)atomic_load_explicit(&g_test_libshare_max, memory_order_acquire);
}
static int mad_libshare_query_pressure(void) {
  return atomic_load_explicit(&g_test_pressure_level, memory_order_acquire);
}

#include "libshare_extracted.h"

struct libshare_worker_ctx {
  unsigned tid;
  unsigned iters;
  unsigned key_space;
  obj_handle_t *libs;
  obj_handle_t *fns;
  _Atomic int *stop_flag;
  uint64_t hits;
  uint64_t adds;
};

static const obj_handle_t kLibshareTestDevice = (obj_handle_t)0xdeadbeefULL;
static const obj_handle_t kLibshareOtherDevice = (obj_handle_t)0xfeedfaceULL;

static void *libshare_stress_worker(void *arg) {
  struct libshare_worker_ctx *c = (struct libshare_worker_ctx *)arg;
  uint64_t rng = 0x9e3779b97f4a7c15ull ^ ((uint64_t)(c->tid + 1) * 0xbf58476d1ce4e5b9ull);
  for (unsigned i = 0; i < c->iters; i++) {
    rng ^= rng >> 12;
    rng ^= rng << 25;
    rng ^= rng >> 27;
    unsigned k = (unsigned)((rng * 0x2545f4914f6cdd1dull) % c->key_space);
    UINT64 k0 = 0x100000000ull + (UINT64)k * 0x9e3779b1ull;
    UINT64 k1 = 0x200000000ull + (UINT64)k * 0x85ebca77ull;
    obj_handle_t lib = 0, fn = 0;
    if (mad_libshare_find(kLibshareTestDevice, k0, k1, &lib, &fn)) {
      struct fake_mtl_obj *lo = (struct fake_mtl_obj *)lib;
      struct fake_mtl_obj *fo = (struct fake_mtl_obj *)fn;
      assert(atomic_load_explicit(&lo->freed, memory_order_acquire) == 0);
      assert(atomic_load_explicit(&fo->freed, memory_order_acquire) == 0);
      assert(lo->tag == k && lo->kind == 1);
      assert(fo->tag == k && fo->kind == 2);
      NSObject_release(fn);
      NSObject_release(lib);
      c->hits++;
    } else {
      mad_libshare_add(kLibshareTestDevice, k0, k1, c->libs[k], c->fns[k]);
      c->adds++;
    }
  }
  return NULL;
}

static void *libshare_pressure_oscillator(void *arg) {
  _Atomic int *stop = (_Atomic int *)arg;
  int step = 0;
  static const int pattern[8] = {0, 1, 2, 3, 2, 1, 0, 1};
  while (!atomic_load_explicit(stop, memory_order_acquire)) {
    atomic_store_explicit(&g_test_pressure_level, pattern[step & 7], memory_order_release);
    mad_libshare_trim_for_pressure();
    step++;
    usleep(500);
  }
  return NULL;
}

static void run_libshare_tests(void) {
  printf("=== Test 4: Extracted madeira_d3d12.c g_libshare Bounded LRU + Pressure + Concurrency ===\n");

  /* 4a: Exact LRU ordering & bounded max cap */
  atomic_store_explicit(&g_test_libshare_max, 32, memory_order_release);
  atomic_store_explicit(&g_test_pressure_level, 0, memory_order_release);

  obj_handle_t libs[40], fns[40];
  for (uint32_t i = 0; i < 40; i++) {
    libs[i] = fake_obj_create(i, 1);
    fns[i] = fake_obj_create(i, 2);
  }
  for (uint32_t i = 0; i < 32; i++) {
    mad_libshare_add(kLibshareTestDevice, 1000 + i, 2000 + i, libs[i], fns[i]);
  }
  assert(g_libshare_n == 32);

  /* Device isolation check */
  {
    obj_handle_t l = 0, f = 0;
    assert(mad_libshare_find(kLibshareOtherDevice, 1000, 2000, &l, &f) == 0);
  }

  /* Refresh keys 0..7 so keys 8..15 become the oldest LRU victims */
  for (uint32_t i = 0; i < 8; i++) {
    obj_handle_t l = 0, f = 0;
    assert(mad_libshare_find(kLibshareTestDevice, 1000 + i, 2000 + i, &l, &f) == 1);
    assert(l == libs[i] && f == fns[i]);
    NSObject_release(f);
    NSObject_release(l);
  }

  /* Insert 8 new keys (32..39) -> must evict 8..15, keep 0..7 and 16..39 */
  for (uint32_t i = 32; i < 40; i++) {
    mad_libshare_add(kLibshareTestDevice, 1000 + i, 2000 + i, libs[i], fns[i]);
    assert(g_libshare_n <= 32);
  }
  assert(g_libshare_n == 32);

  for (uint32_t i = 0; i < 8; i++) {
    obj_handle_t l = 0, f = 0;
    assert(mad_libshare_find(kLibshareTestDevice, 1000 + i, 2000 + i, &l, &f) == 1);
    NSObject_release(f);
    NSObject_release(l);
  }
  for (uint32_t i = 8; i < 16; i++) {
    obj_handle_t l = 0, f = 0;
    assert(mad_libshare_find(kLibshareTestDevice, 1000 + i, 2000 + i, &l, &f) == 0);
    /* Caller still holds refcount 1; table released its reference cleanly */
    assert(atomic_load(&((struct fake_mtl_obj *)libs[i])->refs) == 1);
    assert(atomic_load(&((struct fake_mtl_obj *)fns[i])->refs) == 1);
  }
  for (uint32_t i = 32; i < 40; i++) {
    obj_handle_t l = 0, f = 0;
    assert(mad_libshare_find(kLibshareTestDevice, 1000 + i, 2000 + i, &l, &f) == 1);
    NSObject_release(f);
    NSObject_release(l);
  }

  /* Drain to 0 and release caller refs */
  atomic_store_explicit(&g_test_pressure_level, 3, memory_order_release);
  mad_libshare_trim_for_pressure();
  assert(g_libshare_n == 0);
  for (uint32_t i = 0; i < 40; i++) {
    NSObject_release(fns[i]);
    NSObject_release(libs[i]);
  }
  assert(atomic_load(&g_fake_live_objects) == 0);
  printf("  [PASS] 4a: Exact LRU eviction & refcount balance (live=0)\n");

  /* 4b: Pressure-tiered shrinkage (default 2048 -> 512 -> 128 -> 0) + live PSO safety */
  atomic_store_explicit(&g_test_libshare_max, 2048, memory_order_release);
  atomic_store_explicit(&g_test_pressure_level, 0, memory_order_release);

  const uint32_t N = 1200;
  obj_handle_t *blibs = (obj_handle_t *)malloc(N * sizeof(obj_handle_t));
  obj_handle_t *bfns = (obj_handle_t *)malloc(N * sizeof(obj_handle_t));
  for (uint32_t i = 0; i < N; i++) {
    blibs[i] = fake_obj_create(i, 1);
    bfns[i] = fake_obj_create(i, 2);
    mad_libshare_add(kLibshareTestDevice, 50000 + i, 90000 + i, blibs[i], bfns[i]);
  }
  assert(g_libshare_n == N);

  /* Hold a live PSO reference to key 0 (the oldest entry) to prove eviction never harms live PSOs */
  obj_handle_t live_pso_lib = 0, live_pso_fn = 0;
  assert(mad_libshare_find(kLibshareTestDevice, 50000, 90000, &live_pso_lib, &live_pso_fn) == 1);

  /* Tier 1 (>5500 MB): cap 512 */
  atomic_store_explicit(&g_test_pressure_level, 1, memory_order_release);
  mad_libshare_trim_for_pressure();
  assert(g_libshare_n == 512);

  /* Tier 2 (>6200 MB): cap 128 */
  atomic_store_explicit(&g_test_pressure_level, 2, memory_order_release);
  mad_libshare_trim_for_pressure();
  assert(g_libshare_n == 128);

  /* Tier 3 (>6800 MB): cap 0, new inserts rejected */
  atomic_store_explicit(&g_test_pressure_level, 3, memory_order_release);
  mad_libshare_add(kLibshareTestDevice, 50000 + 1, 90000 + 1, blibs[1], bfns[1]);
  assert(g_libshare_n == 0);

  /* Live PSO handle MUST still be alive and valid! */
  assert(atomic_load(&((struct fake_mtl_obj *)live_pso_lib)->freed) == 0);
  assert(atomic_load(&((struct fake_mtl_obj *)live_pso_fn)->freed) == 0);
  assert(atomic_load(&((struct fake_mtl_obj *)live_pso_lib)->refs) >= 2);
  NSObject_release(live_pso_fn);
  NSObject_release(live_pso_lib);

  for (uint32_t i = 0; i < N; i++) {
    NSObject_release(bfns[i]);
    NSObject_release(blibs[i]);
  }
  free(blibs);
  free(bfns);
  assert(atomic_load(&g_fake_live_objects) == 0);
  printf("  [PASS] 4b: Pressure-tiered shrinkage 1200 -> 512 -> 128 -> 0 & live PSO safety\n");

  /* 4c: 8-thread concurrent stress + pressure oscillator (ASan/UBSan + TSan) */
  atomic_store_explicit(&g_test_libshare_max, 64, memory_order_release);
  atomic_store_explicit(&g_test_pressure_level, 0, memory_order_release);

  const unsigned KSPACE = 320;
  obj_handle_t *slibs = (obj_handle_t *)malloc(KSPACE * sizeof(obj_handle_t));
  obj_handle_t *sfns = (obj_handle_t *)malloc(KSPACE * sizeof(obj_handle_t));
  for (unsigned i = 0; i < KSPACE; i++) {
    slibs[i] = fake_obj_create(i, 1);
    sfns[i] = fake_obj_create(i, 2);
  }

  _Atomic int stop_osc = 0;
  pthread_t osc_th;
  pthread_t workers[8];
  struct libshare_worker_ctx ctxs[8];
  assert(pthread_create(&osc_th, NULL, libshare_pressure_oscillator, &stop_osc) == 0);
  for (unsigned t = 0; t < 8; t++) {
    ctxs[t].tid = t;
    ctxs[t].iters = 4000;
    ctxs[t].key_space = KSPACE;
    ctxs[t].libs = slibs;
    ctxs[t].fns = sfns;
    ctxs[t].stop_flag = &stop_osc;
    ctxs[t].hits = 0;
    ctxs[t].adds = 0;
    assert(pthread_create(&workers[t], NULL, libshare_stress_worker, &ctxs[t]) == 0);
  }
  uint64_t total_hits = 0, total_adds = 0;
  for (unsigned t = 0; t < 8; t++) {
    pthread_join(workers[t], NULL);
    total_hits += ctxs[t].hits;
    total_adds += ctxs[t].adds;
  }
  atomic_store_explicit(&stop_osc, 1, memory_order_release);
  pthread_join(osc_th, NULL);

  atomic_store_explicit(&g_test_pressure_level, 3, memory_order_release);
  mad_libshare_trim_for_pressure();
  assert(g_libshare_n == 0);
  for (unsigned i = 0; i < KSPACE; i++) {
    NSObject_release(sfns[i]);
    NSObject_release(slibs[i]);
  }
  free(slibs);
  free(sfns);
  assert(atomic_load(&g_fake_live_objects) == 0);
  free(g_libshare);
  free(g_libshare_lru);
  g_libshare = NULL;
  g_libshare_lru = NULL;
  g_libshare_cap = 0;
  printf("  [PASS] 4c: 8-thread stress (hits=%llu adds=%llu evicted=%ld live=0 unlock-before-release=100%%)\n",
         (unsigned long long)total_hits, (unsigned long long)total_adds,
         (long)__atomic_load_n(&g_libshare_evicted, __ATOMIC_RELAXED));
}

#endif /* DECK_WITH_LIBSHARE || DECK_LIBSHARE_ONLY */

/* ============================================================================
 * Tests 1..3: Real-GPU Metal 4 / Metal 3 / Concurrency / Rotation / Cap / Ops
 * ============================================================================ */
#ifndef DECK_LIBSHARE_ONLY

static NSString *kTestShaderSource =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "constant uint kMul [[function_constant(0)]];\n"
     "constant uint kAdd [[function_constant(1)]];\n"
     "kernel void test_compute(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
     "  uint v = i * kMul + kAdd;\n"
     "  for (uint r = 0; r < 8; r++) { v = (v ^ (v >> 5)) * 2654435761u + (kMul ^ r); }\n"
     "  out[i] = (i * kMul + kAdd) ^ (v & 0u);\n"
     "}\n"
     "struct VOut { float4 pos [[position]]; float4 col; };\n"
     "vertex VOut test_vs(uint vid [[vertex_id]]) {\n"
     "  float2 pts[3] = { float2(-1,-1), float2(3,-1), float2(-1,3) };\n"
     "  VOut o;\n"
     "  o.pos = float4(pts[vid % 3], 0.0, 1.0);\n"
     "  o.col = float4(float(kMul & 255u) / 255.0, float(kAdd & 255u) / 255.0, 0.5, 1.0);\n"
     "  return o;\n"
     "}\n"
     "fragment float4 test_fs(VOut in [[stage_in]]) {\n"
     "  float4 c = in.col;\n"
     "  for (uint r = 0; r < 4; r++) { c = mix(c, in.col, 0.5); }\n"
     "  return c;\n"
     "}\n";

/* Model a library retaining a cached function and also exercise 24 real
 * (MTLLibrary, MTLFunction) pairs (ordinary + specialized). Archive metadata
 * must never keep the source library alive, and expired lookups must return
 * nil and increment the expired fallback counter. */
static void check_archive_function_ownership(id<MTLDevice> dev) {
  uint64_t expired0 = deck_arch_fn_lib_expired_count();
  uint64_t expected_expired = 0;

  /* Part 1: explicit retain cycle simulation (library retains cached fn). */
  NSHashTable *libraries = [NSHashTable weakObjectsHashTable];
  NSHashTable *functions = [NSHashTable weakObjectsHashTable];
  for (int specialized = 0; specialized <= 1; ++specialized) {
    @autoreleasepool {
      NSObject *fn = [[NSObject alloc] init];
      [functions addObject:fn];
      @autoreleasepool {
        NSMutableArray *lib = [[NSMutableArray alloc] initWithObjects:fn, nil];
        MTLFunctionConstantValues *values = specialized ? [[MTLFunctionConstantValues alloc] init] : nil;
        [libraries addObject:lib];
        deck_arch_tag_function((id<MTLFunction>)fn, (id<MTLLibrary>)lib, @"probe", values);
        DECK_ARCH_OBJ_RELEASE(values);
        DECK_ARCH_OBJ_RELEASE(lib);
      }
      assert(libraries.anyObject == nil);
#if DECK_ARCH_HAS_MTL4_SDK
      if (@available(macOS 26.0, iOS 26.0, *)) {
        assert(deck_arch_make_mtl4_fn_retained((id<MTLFunction>)fn) == nil);
        expected_expired++;
      }
#endif
      DECK_ARCH_OBJ_RELEASE(fn);
    }
    assert(functions.anyObject == nil);
  }

  /* Part 2: 24 real Metal (library, function) pairs (12 ordinary + 12 specialized).
   * Note: MTL_DEBUG_LAYER=1 wraps and internally retains MTLDebugLibrary/MTLDebugFunction,
   * so strict deallocation assertions run with debug layer disabled (--ownership-only in check.sh). */
  const char *dbg_env = getenv("MTL_DEBUG_LAYER");
  int debug_layer = (dbg_env && dbg_env[0] && strcmp(dbg_env, "0") != 0);
  NSHashTable *real_libs = [NSHashTable weakObjectsHashTable];
  NSHashTable *real_fns = [NSHashTable weakObjectsHashTable];
  const uint32_t pairs = 24u;
  for (uint32_t i = 0; i < pairs; i++) {
    @autoreleasepool {
      NSString *src = [NSString stringWithFormat:
          @"#include <metal_stdlib>\n"
           "using namespace metal;\n"
           "constant uint kMul [[function_constant(0)]];\n"
           "kernel void own_%u(device uint *o [[buffer(0)]], uint id [[thread_position_in_grid]]) {\n"
           "  o[id] = id + %uu;\n"
           "}\n"
           "kernel void own_spec_%u(device uint *o [[buffer(0)]], uint id [[thread_position_in_grid]]) {\n"
           "  o[id] = id * kMul + %uu;\n"
           "}\n", i, i, i, i];
      NSError *err = nil;
      id<MTLLibrary> rlib = [dev newLibraryWithSource:src options:nil error:&err];
      assert(rlib != nil && err == nil);
      id<MTLFunction> rfn = nil;
      @autoreleasepool {
        if ((i & 1u) == 0u) {
          NSString *nm = [NSString stringWithFormat:@"own_%u", i];
          rfn = [rlib newFunctionWithName:nm];
          assert(rfn != nil);
          deck_arch_tag_function(rfn, rlib, nm, nil);
        } else {
          NSString *nm = [NSString stringWithFormat:@"own_spec_%u", i];
          MTLFunctionConstantValues *cv = [[MTLFunctionConstantValues alloc] init];
          uint32_t mul = i + 3u;
          [cv setConstantValue:&mul type:MTLDataTypeUInt atIndex:0];
          rfn = [rlib newFunctionWithName:nm constantValues:cv error:&err];
          assert(rfn != nil && err == nil);
          deck_arch_tag_function(rfn, rlib, nm, cv);
          DECK_ARCH_OBJ_RELEASE(cv);
        }
#if DECK_ARCH_HAS_MTL4_SDK
        if (@available(macOS 26.0, iOS 26.0, *)) {
          MTL4FunctionDescriptor *fd = deck_arch_make_mtl4_fn_retained(rfn);
          assert(fd != nil);
          DECK_ARCH_OBJ_RELEASE(fd);
        }
#endif
        [real_libs addObject:rlib];
        [real_fns addObject:rfn];
        DECK_ARCH_OBJ_RELEASE(rlib);
      }
      if (!debug_layer) {
        assert(real_libs.allObjects.count == 0);
#if DECK_ARCH_HAS_MTL4_SDK
        if (@available(macOS 26.0, iOS 26.0, *)) {
          assert(deck_arch_make_mtl4_fn_retained(rfn) == nil);
          expected_expired++;
        }
#endif
        DECK_ARCH_OBJ_RELEASE(rfn);
        assert(real_fns.allObjects.count == 0);
      } else {
        DECK_ARCH_OBJ_RELEASE(rfn);
      }
    }
  }
  assert(deck_arch_fn_lib_expired_count() - expired0 == expected_expired);
  printf("Archive metadata lifetime (24 real lib/fn pairs, debug_layer=%d) and expired-library telemetry OK (expired=+%llu)\n",
         debug_layer, (unsigned long long)expected_expired);
}

static id<MTLFunction> make_tagged_fn(id<MTLLibrary> lib, NSString *name, uint32_t mul, uint32_t add) {
  MTLFunctionConstantValues *cv = [[MTLFunctionConstantValues alloc] init];
  [cv setConstantValue:&mul type:MTLDataTypeUInt atIndex:0];
  [cv setConstantValue:&add type:MTLDataTypeUInt atIndex:1];
  NSError *err = nil;
  id<MTLFunction> fn = [lib newFunctionWithName:name constantValues:cv error:&err];
  assert(fn != nil && err == nil);
  deck_arch_tag_function(fn, lib, name, cv);
  DECK_ARCH_OBJ_RELEASE(cv);
  return fn;
}

static MTLComputePipelineDescriptor *make_compute_desc(id<MTLLibrary> lib, uint32_t idx) {
  id<MTLFunction> fn = make_tagged_fn(lib, @"test_compute", idx + 3u, idx * 7u + 1u);
  MTLComputePipelineDescriptor *d = [[MTLComputePipelineDescriptor alloc] init];
  d.computeFunction = fn;
  d.threadGroupSizeIsMultipleOfThreadExecutionWidth = (idx & 1u) ? YES : NO;
  DECK_ARCH_OBJ_RELEASE(fn);
  return d;
}

static MTLRenderPipelineDescriptor *make_render_desc(id<MTLLibrary> lib, uint32_t idx) {
  id<MTLFunction> vs = make_tagged_fn(lib, @"test_vs", idx + 1u, idx * 3u + 5u);
  id<MTLFunction> fs = make_tagged_fn(lib, @"test_fs", idx + 1u, idx * 3u + 5u);
  MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
  d.vertexFunction = vs;
  d.fragmentFunction = fs;
  d.rasterSampleCount = 1;
  d.rasterizationEnabled = YES;
  d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
  d.colorAttachments[0].pixelFormat = (idx & 1u) ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatBGRA8Unorm;
  d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
  d.colorAttachments[0].blendingEnabled = (idx & 2u) ? YES : NO;
  if (d.colorAttachments[0].blendingEnabled) {
    d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
    d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
  }
  d.colorAttachments[0].writeMask = MTLColorWriteMaskAll;
  DECK_ARCH_OBJ_RELEASE(vs);
  DECK_ARCH_OBJ_RELEASE(fs);
  return d;
}

static void verify_gpu_compute_and_render(id<MTLDevice> dev, id<MTLComputePipelineState> cps,
                                          uint32_t c_idx, id<MTLRenderPipelineState> rps) {
  @autoreleasepool {
    id<MTLCommandQueue> q = [dev newCommandQueue];
    assert(q != nil);
    id<MTLBuffer> buf = [dev newBufferWithLength:64 * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    memset(buf.contents, 0, 64 * sizeof(uint32_t));

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:16
                                                                                 height:16
                                                                              mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> ctex = [dev newTextureWithDescriptor:td];

    MTLTextureDescriptor *dtd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                   width:16
                                                                                  height:16
                                                                               mipmapped:NO];
    dtd.usage = MTLTextureUsageRenderTarget;
    dtd.storageMode = MTLStorageModePrivate;
    id<MTLTexture> dtex = [dev newTextureWithDescriptor:dtd];

    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLComputeCommandEncoder> cenc = [cb computeCommandEncoder];
    [cenc setComputePipelineState:cps];
    [cenc setBuffer:buf offset:0 atIndex:0];
    [cenc dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
    [cenc endEncoding];

    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = ctex;
    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
    rpd.depthAttachment.texture = dtex;
    rpd.depthAttachment.loadAction = MTLLoadActionClear;
    rpd.depthAttachment.storeAction = MTLStoreActionDontCare;
    id<MTLRenderCommandEncoder> renc = [cb renderCommandEncoderWithDescriptor:rpd];
    [renc setRenderPipelineState:rps];
    [renc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [renc endEncoding];

    [cb commit];
    [cb waitUntilCompleted];
    assert(cb.status == MTLCommandBufferStatusCompleted);

    const uint32_t mul = c_idx + 3u;
    const uint32_t add = c_idx * 7u + 1u;
    const uint32_t *out = (const uint32_t *)buf.contents;
    for (uint32_t i = 0; i < 64; i++) {
      assert(out[i] == i * mul + add);
    }
    DECK_ARCH_OBJ_RELEASE(dtex);
    DECK_ARCH_OBJ_RELEASE(ctex);
    DECK_ARCH_OBJ_RELEASE(buf);
    DECK_ARCH_OBJ_RELEASE(q);
  }
}

static unsigned count_files_with_suffix(const char *dir, const char *suffix) {
  DIR *d = opendir(dir);
  unsigned cnt = 0;
  size_t slen = strlen(suffix);
  if (!d) return 0;
  struct dirent *e;
  while ((e = readdir(d))) {
    size_t len = strlen(e->d_name);
    if (len >= slen && strcmp(e->d_name + len - slen, suffix) == 0) cnt++;
  }
  closedir(d);
  return cnt;
}

static id<MTLLibrary> load_test_library(id<MTLDevice> dev, const char *root_tmp) {
  NSError *err = nil;
  const char *precompiled = getenv("DECK_TEST_METALLIB");
  char auto_path[1024] = {0};
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
  /* Apple's libCoreFSCache performs O(N^2) realloc inside ASan (and heavy tracking under TSan)
   * when compiling MSL source in-process; precompiling once via xcrun metal + newLibraryWithData:
   * both avoids that macOS sanitizer pitfall and matches WineMetal's real binary load path. */
  if ((!precompiled || !*precompiled) && root_tmp) {
    char src_path[1024], air_path[1024], cmd[3500];
    snprintf(src_path, sizeof src_path, "%s/deck_test.metal", root_tmp);
    snprintf(air_path, sizeof air_path, "%s/deck_test.air", root_tmp);
    snprintf(auto_path, sizeof auto_path, "%s/deck_test.metallib", root_tmp);
    if (access(auto_path, R_OK) != 0) {
      FILE *f = fopen(src_path, "wb");
      if (f) {
        const char *s = kTestShaderSource.UTF8String;
        fwrite(s, 1, strlen(s), f);
        fclose(f);
        snprintf(cmd, sizeof cmd,
                 "xcrun --sdk macosx metal -c '%s' -o '%s' && xcrun --sdk macosx metallib '%s' -o '%s'",
                 src_path, air_path, air_path, auto_path);
        if (system(cmd) == 0 && access(auto_path, R_OK) == 0) precompiled = auto_path;
      }
    } else {
      precompiled = auto_path;
    }
  }
#else
  (void)root_tmp;
  (void)auto_path;
#endif
  if (precompiled && *precompiled) {
    NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:precompiled]];
    if (data && data.length > 0) {
      dispatch_data_t dd = dispatch_data_create(data.bytes, data.length,
                                                dispatch_get_global_queue(0, 0),
                                                DISPATCH_DATA_DESTRUCTOR_DEFAULT);
      id<MTLLibrary> lib = [dev newLibraryWithData:dd error:&err];
      DECK_ARCH_OBJ_RELEASE(dd);
      assert(lib != nil && err == nil);
      return lib;
    }
  }
  id<MTLLibrary> lib = [dev newLibraryWithSource:kTestShaderSource options:nil error:&err];
  assert(lib != nil && err == nil);
  return lib;
}

static int run_warm_child_probe(const char *dir) {
  @autoreleasepool {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    assert(dev != nil);
    NSError *err = nil;
    id<MTLLibrary> lib = load_test_library(dev, NULL);

    setenv("MADEIRA_PSO_ARCHIVE_MTL4", "1", 1);
    setenv("MADEIRA_ARCH_CHUNK", "64", 1);
    unsetenv("MADEIRA_PS_CLAMP");

    struct deck_pipeline_archive warm;
    deck_arch_init(&warm);
    assert(deck_arch_set_dir(&warm, dir) == 1);

    uint64_t t0 = deck_arch_now_ns();
    for (uint32_t i = 0; i < 96; i++) {
      @autoreleasepool {
        MTLComputePipelineDescriptor *d = make_compute_desc(lib, i);
        id<MTLComputePipelineState> pso = deck_arch_new_compute_pso(&warm, dev, d, MTLPipelineOptionNone, &err);
        assert(pso != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(pso);
        DECK_ARCH_OBJ_RELEASE(d);
      }
    }
    for (uint32_t i = 0; i < 96; i++) {
      @autoreleasepool {
        MTLRenderPipelineDescriptor *d = make_render_desc(lib, i);
        id<MTLRenderPipelineState> pso = deck_arch_new_render_pso(&warm, dev, d, MTLPipelineOptionNone, 0, &err);
        assert(pso != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(pso);
        DECK_ARCH_OBJ_RELEASE(d);
      }
    }
    uint64_t dt_ns = deck_arch_now_ns() - t0;
    malloc_zone_pressure_relief(NULL, 0);
    uint64_t warm_kb = deck_arch_phys_footprint_bytes() >> 10;

    struct deck_archive_stats st;
    deck_arch_get_stats(&warm, &st);
    assert(st.mode == 4 && st.chunks == 3 && st.hits == 192 && st.misses == 0);
    printf("WARM_CHILD hits=%llu misses=%llu chunks=%llu ms=%.1f phys_kb=%llu\n",
           (unsigned long long)st.hits, (unsigned long long)st.misses,
           (unsigned long long)st.chunks, dt_ns / 1e6, (unsigned long long)warm_kb);
    deck_arch_destroy(&warm, 0);
    DECK_ARCH_OBJ_RELEASE(lib);
    DECK_ARCH_OBJ_RELEASE(dev);
  }
  return 0;
}

static uint64_t spawn_warm_child_and_get_phys_kb(const char *self_exe, const char *dir) {
  int pfd[2];
  assert(pipe(pfd) == 0);
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_adddup2(&fa, pfd[1], STDOUT_FILENO);
  posix_spawn_file_actions_addclose(&fa, pfd[0]);
  posix_spawn_file_actions_addclose(&fa, pfd[1]);

  char *argv[4] = {(char *)self_exe, (char *)"--warm-child", (char *)dir, NULL};
  pid_t pid = 0;
  int rc = posix_spawn(&pid, self_exe, &fa, NULL, argv, environ);
  posix_spawn_file_actions_destroy(&fa);
  close(pfd[1]);
  assert(rc == 0);

  char buf[512];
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
  assert(WIFEXITED(status) && WEXITSTATUS(status) == 0);

  const char *pk = strstr(buf, "phys_kb=");
  assert(pk != NULL);
  return strtoull(pk + 8, NULL, 10);
}

static void run_metal4_persistence_test(const char *self_exe, id<MTLDevice> dev, id<MTLLibrary> lib,
                                        const char *root_tmp) {
  printf("=== Test 1: Metal 4 Chunked MTL4Archive Cold -> Flush -> Destroy -> Warm Hit ===\n");
  assert(deck_arch_device_supports_mtl4(dev));

  char dir[1024];
  snprintf(dir, sizeof dir, "%s/m4-persist", root_tmp);
  setenv("MADEIRA_PSO_ARCHIVE_MTL4", "1", 1);
  setenv("MADEIRA_ARCH_CHUNK", "64", 1);
  setenv("MADEIRA_PSO_ARCHIVE_MB", "256", 1);
  unsetenv("MADEIRA_PSO_ARCHIVE_MAX_BYTES");
  setenv("MADEIRA_ARCH_COMPILER_ROTATE", "4096", 1);
  unsetenv("MADEIRA_PS_CLAMP");

  const uint32_t N_COMP = 96;
  const uint32_t N_REND = 96;
  const uint32_t N_TOT = N_COMP + N_REND;

  /* Cold session */
  struct deck_pipeline_archive cold;
  deck_arch_init(&cold);
  assert(deck_arch_set_dir(&cold, dir) == 1);

  uint64_t t0 = deck_arch_now_ns();
  for (uint32_t i = 0; i < N_COMP; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *d = make_compute_desc(lib, i);
      NSError *err = nil;
      id<MTLComputePipelineState> pso = deck_arch_new_compute_pso(&cold, dev, d, MTLPipelineOptionNone, &err);
      assert(pso != nil && err == nil);
      DECK_ARCH_OBJ_RELEASE(pso);
      DECK_ARCH_OBJ_RELEASE(d);
    }
  }
  for (uint32_t i = 0; i < N_REND; i++) {
    @autoreleasepool {
      MTLRenderPipelineDescriptor *d = make_render_desc(lib, i);
      NSError *err = nil;
      id<MTLRenderPipelineState> pso = deck_arch_new_render_pso(&cold, dev, d, MTLPipelineOptionNone, 0, &err);
      assert(pso != nil && err == nil);
      DECK_ARCH_OBJ_RELEASE(pso);
      DECK_ARCH_OBJ_RELEASE(d);
    }
  }
  uint64_t t_cold_ns = deck_arch_now_ns() - t0;
  uint64_t cold_peak_kb = deck_arch_phys_footprint_bytes() >> 10;
  deck_arch_flush(&cold, 1);

  struct deck_archive_stats st_cold;
  deck_arch_get_stats(&cold, &st_cold);
  assert(st_cold.mode == 4);
  assert(st_cold.misses == N_TOT);
  assert(st_cold.hits == 0);
  assert(st_cold.chunks == 3); /* 192 / 64 = 3 exact chunks */
  assert(st_cold.pending == 0);
  assert(st_cold.disk_bytes > 0);
  assert(st_cold.rotations >= 3);
  assert(count_files_with_suffix(cold.sub_dir, ".mtl4archive") == 3);
  deck_arch_destroy(&cold, 0);

  /* Verify serializer + capturing MTL4Compiler are immediately deallocated upon flush */
  char fp_dir[1024];
  snprintf(fp_dir, sizeof fp_dir, "%s/m4-dealloc", root_tmp);
  setenv("MADEIRA_ARCH_CHUNK", "512", 1);
  struct deck_pipeline_archive fp_inst;
  deck_arch_init(&fp_inst);
  assert(deck_arch_set_dir(&fp_inst, fp_dir) == 1);
  deck_arch_ensure_loaded(&fp_inst, dev);
#if __has_feature(objc_arc)
  __weak id weak_ser = DECK_ARCH_LOAD_ID(fp_inst.m4_serializer_ref);
  __weak id weak_comp = DECK_ARCH_LOAD_ID(fp_inst.m4_capture_comp_ref);
  assert(weak_ser != nil && weak_comp != nil);
#endif
  for (uint32_t i = 0; i < 8; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 5000u + i);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&fp_inst, dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
  }
  deck_arch_flush(&fp_inst, 1);
#if __has_feature(objc_arc)
  assert(weak_ser == nil && weak_comp == nil);
#endif
  struct deck_archive_stats st_fp;
  deck_arch_get_stats(&fp_inst, &st_fp);
  assert(st_fp.chunks == 1 && st_fp.pending == 0);
  deck_arch_destroy(&fp_inst, 0);

  /* Clean-process warm read-only child measurement (proves zero-compile footprint drop) */
  uint64_t warm_child_kb = spawn_warm_child_and_get_phys_kb(self_exe, dir);
#if !__has_feature(address_sanitizer) && !__has_feature(thread_sanitizer)
  /* Clean warm process (zero pipeline compiler work) must stay strictly lower than cold compile peak. */
  assert(warm_child_kb < cold_peak_kb);
#endif

  /* Warm session: brand-new archive instance reopening read-only chunks from disk */
  setenv("MADEIRA_ARCH_CHUNK", "64", 1);
  struct deck_pipeline_archive warm;
  deck_arch_init(&warm);
  assert(deck_arch_set_dir(&warm, dir) == 1);

  id<MTLComputePipelineState> sample_cps = nil;
  id<MTLRenderPipelineState> sample_rps = nil;
  uint64_t tw0 = deck_arch_now_ns();
  for (uint32_t i = 0; i < N_COMP; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *d = make_compute_desc(lib, i);
      NSError *err = nil;
      id<MTLComputePipelineState> pso = deck_arch_new_compute_pso(&warm, dev, d, MTLPipelineOptionNone, &err);
      assert(pso != nil && err == nil);
      if (i == 17) sample_cps = DECK_ARCH_OBJ_RETAIN(pso);
      DECK_ARCH_OBJ_RELEASE(pso);
      DECK_ARCH_OBJ_RELEASE(d);
    }
  }
  for (uint32_t i = 0; i < N_REND; i++) {
    @autoreleasepool {
      MTLRenderPipelineDescriptor *d = make_render_desc(lib, i);
      NSError *err = nil;
      id<MTLRenderPipelineState> pso = deck_arch_new_render_pso(&warm, dev, d, MTLPipelineOptionNone, 0, &err);
      assert(pso != nil && err == nil);
      if (i == 0) sample_rps = DECK_ARCH_OBJ_RETAIN(pso); /* BGRA8Unorm */
      DECK_ARCH_OBJ_RELEASE(pso);
      DECK_ARCH_OBJ_RELEASE(d);
    }
  }
  uint64_t t_warm_ns = deck_arch_now_ns() - tw0;

  struct deck_archive_stats st_warm;
  deck_arch_get_stats(&warm, &st_warm);
  assert(st_warm.mode == 4);
  assert(st_warm.chunks == 3);
  assert(st_warm.hits == N_TOT);
  assert(st_warm.misses == 0);
  assert(sample_cps != nil && sample_rps != nil);
  verify_gpu_compute_and_render(dev, sample_cps, 17, sample_rps);
  DECK_ARCH_OBJ_RELEASE(sample_cps);
  DECK_ARCH_OBJ_RELEASE(sample_rps);
  deck_arch_destroy(&warm, 0);

  /* Salt isolation verification: changing MADEIRA_PS_CLAMP must select a distinct subdir */
  setenv("MADEIRA_PS_CLAMP", "1", 1);
  struct deck_pipeline_archive salted;
  deck_arch_init(&salted);
  assert(deck_arch_set_dir(&salted, dir) == 1);
  @autoreleasepool {
    MTLComputePipelineDescriptor *d = make_compute_desc(lib, 0);
    NSError *err = nil;
    id<MTLComputePipelineState> pso = deck_arch_new_compute_pso(&salted, dev, d, MTLPipelineOptionNone, &err);
    assert(pso != nil);
    DECK_ARCH_OBJ_RELEASE(pso);
    DECK_ARCH_OBJ_RELEASE(d);
  }
  struct deck_archive_stats st_salt;
  deck_arch_get_stats(&salted, &st_salt);
  assert(st_salt.chunks == 0 && st_salt.hits == 0 && st_salt.misses == 1);
  deck_arch_destroy(&salted, 0);
  unsetenv("MADEIRA_PS_CLAMP");

  printf("  [PASS] Metal 4: cold=%u pipes %.1fms (%.2fms/pso) -> warm=%llu/%u hits %.1fms (%.2fms/pso, %.1fx faster), "
         "chunks=%llu disk=%.1fKB, phys cold=%lluKB vs warm_ro_child=%lluKB (%.1f%%), GPU verified!\n",
         N_TOT, t_cold_ns / 1e6, t_cold_ns / 1e6 / N_TOT,
         (unsigned long long)st_warm.hits, N_TOT, t_warm_ns / 1e6, t_warm_ns / 1e6 / N_TOT,
         t_warm_ns ? ((double)t_cold_ns / (double)t_warm_ns) : 0.0,
         (unsigned long long)st_warm.chunks, st_warm.disk_bytes / 1024.0,
         (unsigned long long)cold_peak_kb, (unsigned long long)warm_child_kb,
         cold_peak_kb ? (100.0 * ((double)warm_child_kb - (double)cold_peak_kb) / (double)cold_peak_kb) : 0.0);
}

static void run_metal3_fallback_test(id<MTLDevice> dev, id<MTLLibrary> lib, const char *root_tmp) {
  printf("=== Test 2: Metal 3 MTLBinaryArchive Fallback Path ===\n");
  char dir[1024];
  snprintf(dir, sizeof dir, "%s/m3-fallback", root_tmp);
  setenv("MADEIRA_PSO_ARCHIVE_MTL4", "0", 1);
  setenv("MADEIRA_ARCH_CHUNK", "16", 1);
  setenv("MADEIRA_PSO_ARCHIVE_MB", "128", 1);
  unsetenv("MADEIRA_PSO_ARCHIVE_MAX_BYTES");

  const uint32_t N_EACH = 12;
  struct deck_pipeline_archive m3a;
  deck_arch_init(&m3a);
  assert(deck_arch_set_dir(&m3a, dir) == 1);
  for (uint32_t i = 0; i < N_EACH; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 200u + i);
      MTLRenderPipelineDescriptor *rd = make_render_desc(lib, 200u + i);
      NSError *err = nil;
      id<MTLComputePipelineState> cp = deck_arch_new_compute_pso(&m3a, dev, cd, MTLPipelineOptionNone, &err);
      assert(cp != nil && err == nil);
      id<MTLRenderPipelineState> rp = deck_arch_new_render_pso(&m3a, dev, rd, MTLPipelineOptionNone, 0, &err);
      assert(rp != nil && err == nil);
      DECK_ARCH_OBJ_RELEASE(cp);
      DECK_ARCH_OBJ_RELEASE(rp);
      DECK_ARCH_OBJ_RELEASE(cd);
      DECK_ARCH_OBJ_RELEASE(rd);
    }
  }
  deck_arch_flush(&m3a, 1);
  struct deck_archive_stats st_a;
  deck_arch_get_stats(&m3a, &st_a);
  assert(st_a.mode == 3);
  assert(st_a.chunks >= 1);
  assert(st_a.disk_bytes > 0);
  assert(count_files_with_suffix(m3a.sub_dir, ".metalar") == st_a.chunks);
  deck_arch_destroy(&m3a, 0);

  /* Warm reload in Metal 3 mode */
  struct deck_pipeline_archive m3b;
  deck_arch_init(&m3b);
  assert(deck_arch_set_dir(&m3b, dir) == 1);
  id<MTLComputePipelineState> sample_cp = nil;
  id<MTLRenderPipelineState> sample_rp = nil;
  for (uint32_t i = 0; i < N_EACH; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 200u + i);
      MTLRenderPipelineDescriptor *rd = make_render_desc(lib, 200u + i);
      NSError *err = nil;
      id<MTLComputePipelineState> cp = deck_arch_new_compute_pso(&m3b, dev, cd, MTLPipelineOptionNone, &err);
      assert(cp != nil && err == nil);
      id<MTLRenderPipelineState> rp = deck_arch_new_render_pso(&m3b, dev, rd, MTLPipelineOptionNone, 0, &err);
      assert(rp != nil && err == nil);
      if (i == 0) {
        sample_cp = DECK_ARCH_OBJ_RETAIN(cp);
        sample_rp = DECK_ARCH_OBJ_RETAIN(rp);
      }
      DECK_ARCH_OBJ_RELEASE(cp);
      DECK_ARCH_OBJ_RELEASE(rp);
      DECK_ARCH_OBJ_RELEASE(cd);
      DECK_ARCH_OBJ_RELEASE(rd);
    }
  }
  struct deck_archive_stats st_b;
  deck_arch_get_stats(&m3b, &st_b);
  assert(st_b.mode == 3);
  assert(st_b.hits == N_EACH * 2);
  assert(st_b.misses == 0);
  verify_gpu_compute_and_render(dev, sample_cp, 200u, sample_rp);
  DECK_ARCH_OBJ_RELEASE(sample_cp);
  DECK_ARCH_OBJ_RELEASE(sample_rp);
  deck_arch_destroy(&m3b, 0);
  setenv("MADEIRA_PSO_ARCHIVE_MTL4", "1", 1);

  printf("  [PASS] Metal 3 fallback: chunks=%llu hits=%llu/%u misses=%llu disk=%.1fKB GPU verified!\n",
         (unsigned long long)st_b.chunks, (unsigned long long)st_b.hits, N_EACH * 2,
         (unsigned long long)st_b.misses, st_b.disk_bytes / 1024.0);
}

struct m4_conc_ctx {
  struct deck_pipeline_archive *inst;
  id<MTLDevice> dev;
  id<MTLLibrary> lib;
  unsigned tid;
  unsigned count;
};

static void *m4_conc_worker(void *arg) {
  struct m4_conc_ctx *c = (struct m4_conc_ctx *)arg;
  @autoreleasepool {
    for (unsigned i = 0; i < c->count; i++) {
      /* Mix shared keys (0..15) and per-thread unique keys */
      uint32_t idx = (i & 1u) ? (i % 16u) : (1000u + c->tid * 64u + i);
      NSError *err = nil;
      if ((i + c->tid) & 1u) {
        MTLComputePipelineDescriptor *cd = make_compute_desc(c->lib, idx);
        id<MTLComputePipelineState> p = deck_arch_new_compute_pso(c->inst, c->dev, cd, MTLPipelineOptionNone, &err);
        assert(p != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(p);
        DECK_ARCH_OBJ_RELEASE(cd);
      } else {
        MTLRenderPipelineDescriptor *rd = make_render_desc(c->lib, idx);
        id<MTLRenderPipelineState> p = deck_arch_new_render_pso(c->inst, c->dev, rd, MTLPipelineOptionNone, 0, &err);
        assert(p != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(p);
        DECK_ARCH_OBJ_RELEASE(rd);
      }
      if (c->tid == 0 && (i % 11u) == 10u) deck_arch_flush(c->inst, 1);
    }
  }
  return NULL;
}

static void run_concurrency_rotation_cap_and_ctl_tests(id<MTLDevice> dev, id<MTLLibrary> lib, const char *root_tmp) {
  printf("=== Test 3: Multi-thread Concurrency + Compiler Rotation + Disk Cap + MadeiraCtl 40..43 ===\n");

  /* 3a: Multi-threaded concurrent lookup/insert + compiler rotation */
  char cdir[1024];
  snprintf(cdir, sizeof cdir, "%s/m4-conc", root_tmp);
  setenv("MADEIRA_PSO_ARCHIVE_MTL4", "1", 1);
  setenv("MADEIRA_ARCH_CHUNK", "16", 1);
  setenv("MADEIRA_ARCH_COMPILER_ROTATE", "10", 1);
  setenv("MADEIRA_PSO_ARCHIVE_MB", "128", 1);
  unsetenv("MADEIRA_PSO_ARCHIVE_MAX_BYTES");

  struct deck_pipeline_archive conc;
  deck_arch_init(&conc);
  assert(deck_arch_set_dir(&conc, cdir) == 1);

  pthread_t th[6];
  struct m4_conc_ctx ctx[6];
  for (unsigned t = 0; t < 6; t++) {
    ctx[t].inst = &conc;
    ctx[t].dev = dev;
    ctx[t].lib = lib;
    ctx[t].tid = t;
    ctx[t].count = 24;
    assert(pthread_create(&th[t], NULL, m4_conc_worker, &ctx[t]) == 0);
  }
  for (unsigned t = 0; t < 6; t++) pthread_join(th[t], NULL);
  deck_arch_flush(&conc, 1);

  struct deck_archive_stats st_conc;
  deck_arch_get_stats(&conc, &st_conc);
  assert(st_conc.mode == 4);
  assert(st_conc.hits + st_conc.misses == 6 * 24);
  assert(st_conc.chunks >= 2);
  assert(st_conc.rotations >= 2);
  deck_arch_destroy(&conc, 0);
  printf("  [PASS] 3a: 6-thread concurrent M4 (hits=%llu misses=%llu chunks=%llu rotations=%llu)\n",
         (unsigned long long)st_conc.hits, (unsigned long long)st_conc.misses,
         (unsigned long long)st_conc.chunks, (unsigned long long)st_conc.rotations);

  /* 3b: Disk cap stops new writes, preserves all readable chunks, and rotates compile-only compiler */
  char capdir[1024];
  snprintf(capdir, sizeof capdir, "%s/m4-cap", root_tmp);
  setenv("MADEIRA_ARCH_CHUNK", "8", 1);
  setenv("MADEIRA_ARCH_COMPILER_ROTATE", "64", 1);
  setenv("MADEIRA_PSO_ARCHIVE_MB", "128", 1);
  unsetenv("MADEIRA_PSO_ARCHIVE_MAX_BYTES");

  struct deck_pipeline_archive cap1;
  deck_arch_init(&cap1);
  assert(deck_arch_set_dir(&cap1, capdir) == 1);
  for (uint32_t i = 0; i < 8; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 3000u + i);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&cap1, dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
  }
  deck_arch_flush(&cap1, 1);
  struct deck_archive_stats st_cap1;
  deck_arch_get_stats(&cap1, &st_cap1);
  assert(st_cap1.chunks == 1 && st_cap1.disk_bytes > 0);
  uint64_t chunk0_bytes = st_cap1.disk_bytes;
  deck_arch_destroy(&cap1, 0);

  /* Reopen with tight byte budget = chunk0_bytes + 1 -> existing chunk stays readable, new chunk blocked */
  char cap_str[32];
  snprintf(cap_str, sizeof cap_str, "%llu", (unsigned long long)(chunk0_bytes + 1));
  setenv("MADEIRA_PSO_ARCHIVE_MAX_BYTES", cap_str, 1);
  setenv("MADEIRA_ARCH_CHUNK", "4", 1);
  setenv("MADEIRA_ARCH_COMPILER_ROTATE", "4", 1);

  struct deck_pipeline_archive cap2;
  deck_arch_init(&cap2);
  assert(deck_arch_set_dir(&cap2, capdir) == 1);
  /* Verify all 8 original pipelines HIT from chunk 0 */
  for (uint32_t i = 0; i < 8; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 3000u + i);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&cap2, dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
  }
  struct deck_archive_stats st_mid;
  deck_arch_get_stats(&cap2, &st_mid);
  assert(st_mid.hits == 8 && st_mid.misses == 0 && st_mid.chunks == 1);

  /* Compile 12 brand-new pipelines: must hit disk cap, drop oversized chunk, rotate compile-only compiler */
  for (uint32_t i = 0; i < 12; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 4000u + i);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&cap2, dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
  }
  deck_arch_flush(&cap2, 1);

  struct deck_archive_stats st_cap2;
  deck_arch_get_stats(&cap2, &st_cap2);
  assert(atomic_load(&cap2.disk_cap_reached) == 1);
  assert(st_cap2.chunks == 1);
  assert(st_cap2.disk_bytes == chunk0_bytes);
  assert(st_cap2.evictions >= 1);
  assert(st_cap2.rotations >= 2);
  assert(count_files_with_suffix(cap2.sub_dir, ".mtl4archive") == 1);

  /* Verify original 8 pipelines STILL HIT after cap enforcement! */
  for (uint32_t i = 0; i < 8; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 3000u + i);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&cap2, dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
  }
  deck_arch_get_stats(&cap2, &st_cap2);
  assert(st_cap2.hits == 16 && st_cap2.misses == 12);
  deck_arch_destroy(&cap2, 0);
  unsetenv("MADEIRA_PSO_ARCHIVE_MAX_BYTES");
  printf("  [PASS] 3b: Disk cap enforced (kept chunk0=%lluB, blocked overflow, rotations=%llu, all 8 orig still HIT)\n",
         (unsigned long long)chunk0_bytes, (unsigned long long)st_cap2.rotations);

  /* 3c: MadeiraCtl op 40..43 */
  uint64_t p_mb = 0, p_lvl = 99;
  unsetenv("MADEIRA_MEM_PRESSURE_OVERRIDE");
  unsetenv("MADEIRA_ARCH_CHUNK");
  unsetenv("MADEIRA_ARCH_COMPILER_ROTATE");
  unsetenv("MADEIRA_ARCH_MAX_INFLIGHT");
  assert(deck_arch_ctl_op40(&p_mb, &p_lvl) == 1);
  assert(p_mb > 0 && p_lvl <= 3);
  for (int lvl = 0; lvl <= 3; lvl++) {
    char s[4];
    snprintf(s, sizeof s, "%d", lvl);
    setenv("MADEIRA_MEM_PRESSURE_OVERRIDE", s, 1);
    assert(deck_arch_ctl_op40(&p_mb, &p_lvl) == 1);
    assert(p_lvl == (uint64_t)lvl);
  }
  unsetenv("MADEIRA_MEM_PRESSURE_OVERRIDE");

  char dxmt_root[1024];
  snprintf(dxmt_root, sizeof dxmt_root, "%s/dxmt-auto", root_tmp);
  setenv("MADEIRA_PSO_ARCHIVE_DIR", dxmt_root, 1);
  setenv("MADEIRA_DXMT_PSO_ARCHIVE", "0", 1);
  assert(deck_arch_ctl_op42(0, NULL) == 0);
  setenv("MADEIRA_DXMT_PSO_ARCHIVE", "1", 1);
  assert(deck_arch_ctl_op42(0, "d3d11test") == 1);
  assert(deck_arch_ctl_op42(0, "d3d11test") == 1); /* idempotent */

  /* Build 2 PSOs via global singleton (simulating DXMT auto-init path) */
  for (uint32_t i = 0; i < 2; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 7000u + i);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(deck_arch_global(), dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
  }
  uint64_t flushed_chunks = 0;
  assert(deck_arch_ctl_op41(&flushed_chunks) == 1);
  assert(flushed_chunks >= 1);

  struct deck_archive_stats qst;
  memset(&qst, 0, sizeof qst);
  uint64_t qlen = sizeof(qst);
  char qname[160] = {0};
  uint32_t qret = deck_arch_ctl_op43((uint64_t)(uintptr_t)&qst, &qlen, qname, sizeof qname);
  assert(qret == 4);
  assert(qst.mode == 4 && qst.chunks >= 1 && qst.misses == 2);
  assert(strstr(qname, "m4 ") != NULL);
  unsetenv("MADEIRA_PSO_ARCHIVE_DIR");
  printf("  [PASS] 3c: MadeiraCtl op 40..43 verified (op40 phys=%lluMB, op41 chunks=%llu, op43='%s')\n",
         (unsigned long long)p_mb, (unsigned long long)flushed_chunks, qname);
}

static int cmp_double_asc(const void *a, const void *b) {
  double x = *(const double *)a;
  double y = *(const double *)b;
  return (x < y) ? -1 : ((x > y) ? 1 : 0);
}

static int run_warm_async_child_probe(const char *dir, uint32_t base_offset) {
  @autoreleasepool {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    assert(dev != nil);
    NSError *err = nil;
    id<MTLLibrary> lib = load_test_library(dev, NULL);

    setenv("MADEIRA_PSO_ARCHIVE_MTL4", "1", 1);
    unsetenv("MADEIRA_ARCH_CHUNK");
    unsetenv("MADEIRA_PS_CLAMP");

    struct deck_pipeline_archive warm;
    deck_arch_init(&warm);
    assert(deck_arch_set_dir(&warm, dir) == 1);

    id<MTLComputePipelineState> sample_cps = nil;
    id<MTLRenderPipelineState> sample_rps = nil;
    uint64_t t0 = deck_arch_now_ns();
    for (uint32_t i = 0; i < 96; i++) {
      @autoreleasepool {
        MTLComputePipelineDescriptor *d = make_compute_desc(lib, base_offset + i);
        id<MTLComputePipelineState> pso = deck_arch_new_compute_pso(&warm, dev, d, MTLPipelineOptionNone, &err);
        assert(pso != nil && err == nil);
        if (i == 17) sample_cps = DECK_ARCH_OBJ_RETAIN(pso); /* chunk 0 (async flushed) */
        DECK_ARCH_OBJ_RELEASE(pso);
        DECK_ARCH_OBJ_RELEASE(d);
      }
    }
    for (uint32_t i = 0; i < 96; i++) {
      @autoreleasepool {
        MTLRenderPipelineDescriptor *d = make_render_desc(lib, base_offset + i);
        id<MTLRenderPipelineState> pso = deck_arch_new_render_pso(&warm, dev, d, MTLPipelineOptionNone, 0, &err);
        assert(pso != nil && err == nil);
        if (i == 64) sample_rps = DECK_ARCH_OBJ_RETAIN(pso); /* chunk 1 (even -> BGRA8Unorm) */
        DECK_ARCH_OBJ_RELEASE(pso);
        DECK_ARCH_OBJ_RELEASE(d);
      }
    }
    uint64_t dt_ns = deck_arch_now_ns() - t0;
    assert(warm.chunk_limit == 128);
    assert(sample_cps != nil && sample_rps != nil);

    malloc_zone_pressure_relief(NULL, 0);
    uint64_t warm_kb = deck_arch_phys_footprint_bytes() >> 10;

    verify_gpu_compute_and_render(dev, sample_cps, base_offset + 17u, sample_rps);
    DECK_ARCH_OBJ_RELEASE(sample_cps);
    DECK_ARCH_OBJ_RELEASE(sample_rps);

    struct deck_archive_stats st;
    deck_arch_get_stats(&warm, &st);
    assert(st.mode == 4 && st.chunks == 2 && st.hits == 192 && st.misses == 0 && st.pending == 0);
    printf("WARM_ASYNC_CHILD hits=%llu misses=%llu chunks=%llu default_chunk=%u ms=%.2f phys_kb=%llu gpu_ok=1\n",
           (unsigned long long)st.hits, (unsigned long long)st.misses,
           (unsigned long long)st.chunks, warm.chunk_limit, dt_ns / 1e6, (unsigned long long)warm_kb);
    deck_arch_destroy(&warm, 0);
    DECK_ARCH_OBJ_RELEASE(lib);
    DECK_ARCH_OBJ_RELEASE(dev);
  }
  return 0;
}

static void spawn_warm_async_child_and_verify(const char *self_exe, const char *dir, uint32_t base_offset,
                                              double *out_ms, uint64_t *out_phys_kb) {
  int pfd[2];
  assert(pipe(pfd) == 0);
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_adddup2(&fa, pfd[1], STDOUT_FILENO);
  posix_spawn_file_actions_addclose(&fa, pfd[0]);
  posix_spawn_file_actions_addclose(&fa, pfd[1]);

  char off_str[32];
  snprintf(off_str, sizeof off_str, "%u", base_offset);
  char *argv[5] = {(char *)self_exe, (char *)"--warm-child-async", (char *)dir, off_str, NULL};
  pid_t pid = 0;
  int rc = posix_spawn(&pid, self_exe, &fa, NULL, argv, environ);
  posix_spawn_file_actions_destroy(&fa);
  close(pfd[1]);
  assert(rc == 0);

  char buf[512];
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
  assert(WIFEXITED(status) && WEXITSTATUS(status) == 0);
  assert(strstr(buf, "hits=192 misses=0 chunks=2 default_chunk=128") != NULL);
  assert(strstr(buf, "gpu_ok=1") != NULL);
  if (out_ms) {
    const char *p = strstr(buf, "ms=");
    assert(p != NULL);
    *out_ms = strtod(p + 3, NULL);
  }
  if (out_phys_kb) {
    const char *p = strstr(buf, "phys_kb=");
    assert(p != NULL);
    *out_phys_kb = strtoull(p + 8, NULL, 10);
  }
}

struct m4_bp_ctx {
  struct deck_pipeline_archive *inst;
  id<MTLDevice> dev;
  id<MTLLibrary> lib;
  unsigned tid;
  unsigned count;
  uint32_t base_offset;
};

static void *m4_backpressure_worker(void *arg) {
  struct m4_bp_ctx *c = (struct m4_bp_ctx *)arg;
  @autoreleasepool {
    for (unsigned i = 0; i < c->count; i++) {
      uint32_t idx = c->base_offset + c->tid * 128u + i;
      NSError *err = nil;
      if ((i + c->tid) & 1u) {
        MTLComputePipelineDescriptor *cd = make_compute_desc(c->lib, idx);
        id<MTLComputePipelineState> p = deck_arch_new_compute_pso(c->inst, c->dev, cd, MTLPipelineOptionNone, &err);
        assert(p != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(p);
        DECK_ARCH_OBJ_RELEASE(cd);
      } else {
        MTLRenderPipelineDescriptor *rd = make_render_desc(c->lib, idx);
        id<MTLRenderPipelineState> p = deck_arch_new_render_pso(c->inst, c->dev, rd, MTLPipelineOptionNone, 0, &err);
        assert(p != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(p);
        DECK_ARCH_OBJ_RELEASE(rd);
      }
      if (c->tid == 0 && (i % 15u) == 14u) deck_arch_flush(c->inst, 1);
    }
  }
  return NULL;
}

static void run_async_chunk_boundary_test(const char *self_exe, id<MTLDevice> dev, id<MTLLibrary> lib,
                                          const char *root_tmp) {
  printf("=== Test 5: Chunk=128 Non-Blocking Async Flush Latency + op 41 Drain + __weak + Backpressure ===\n");
  assert(deck_arch_device_supports_mtl4(dev));

  /* 5a: Default chunk=128 non-blocking boundary test (192 PSOs = 128 async + 64 drained) */
  char adir[1024];
  snprintf(adir, sizeof adir, "%s/m4-async-128", root_tmp);
  setenv("MADEIRA_PSO_ARCHIVE_MTL4", "1", 1);
  unsetenv("MADEIRA_ARCH_CHUNK"); /* Verify tuned default == 128 */
  unsetenv("MADEIRA_ARCH_MAX_INFLIGHT");
  setenv("MADEIRA_PSO_ARCHIVE_MB", "256", 1);
  unsetenv("MADEIRA_PSO_ARCHIVE_MAX_BYTES");
  setenv("MADEIRA_ARCH_COMPILER_ROTATE", "4096", 1);
  unsetenv("MADEIRA_PS_CLAMP");
  unsetenv("MADEIRA_MEM_PRESSURE_OVERRIDE");

  const uint32_t BASE_OFF = 20000u;
  const uint32_t N_COMP = 96u;
  const uint32_t N_REND = 96u;
  const uint32_t N_TOT = N_COMP + N_REND;

  struct deck_pipeline_archive async_inst;
  deck_arch_init(&async_inst);
  assert(deck_arch_set_dir(&async_inst, adir) == 1);
  deck_arch_ensure_loaded(&async_inst, dev);
  assert(async_inst.chunk_limit == 128u);
  assert(async_inst.m4_max_inflight == 2u);
  assert(async_inst.m4_flush_q_ref != NULL);

  void *ser0_ptr = async_inst.m4_serializer_ref;
  void *ser1_ptr = NULL;
  assert(ser0_ptr != NULL);
#if __has_feature(objc_arc)
  __weak id weak_ser0 = DECK_ARCH_LOAD_ID(async_inst.m4_serializer_ref);
  __weak id weak_comp0 = DECK_ARCH_LOAD_ID(async_inst.m4_capture_comp_ref);
  __weak id weak_ser1 = nil;
  __weak id weak_comp1 = nil;
  assert(weak_ser0 != nil && weak_comp0 != nil);
#endif

  double pso_ms[192];
  uint32_t inflight_at_128 = 0;
  uint64_t chunks_at_128 = 0;
  uint64_t t_all0 = deck_arch_now_ns();
  for (uint32_t i = 0; i < N_TOT; i++) {
    uint64_t tp0 = deck_arch_now_ns();
    @autoreleasepool {
      NSError *err = nil;
      if (i < N_COMP) {
        MTLComputePipelineDescriptor *d = make_compute_desc(lib, BASE_OFF + i);
        id<MTLComputePipelineState> pso = deck_arch_new_compute_pso(&async_inst, dev, d, MTLPipelineOptionNone, &err);
        assert(pso != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(pso);
        DECK_ARCH_OBJ_RELEASE(d);
      } else {
        MTLRenderPipelineDescriptor *d = make_render_desc(lib, BASE_OFF + (i - N_COMP));
        id<MTLRenderPipelineState> pso = deck_arch_new_render_pso(&async_inst, dev, d, MTLPipelineOptionNone, 0, &err);
        assert(pso != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(pso);
        DECK_ARCH_OBJ_RELEASE(d);
      }
    }
    pso_ms[i] = (double)(deck_arch_now_ns() - tp0) / 1e6;

    if (i == 127u) {
      /* Exact 128th PSO boundary: serializer must ALREADY be detached and swapped asynchronously! */
      assert(atomic_load_explicit(&async_inst.m4_async_flushes, memory_order_acquire) == 1u);
      pthread_rwlock_rdlock(&async_inst.capture_lock);
      ser1_ptr = async_inst.m4_serializer_ref;
      assert(ser1_ptr != NULL && ser1_ptr != ser0_ptr);
#if __has_feature(objc_arc)
      weak_ser1 = DECK_ARCH_LOAD_ID(async_inst.m4_serializer_ref);
      weak_comp1 = DECK_ARCH_LOAD_ID(async_inst.m4_capture_comp_ref);
      assert(weak_ser1 != nil && weak_comp1 != nil);
#endif
      pthread_rwlock_unlock(&async_inst.capture_lock);
      inflight_at_128 = atomic_load_explicit(&async_inst.m4_inflight_atomic, memory_order_acquire);
      struct deck_archive_stats st_mid;
      deck_arch_get_stats(&async_inst, &st_mid);
      chunks_at_128 = st_mid.chunks;
    }
  }
  uint64_t t_build_ns = deck_arch_now_ns() - t_all0;

  /* Synchronous drain (same path as MadeiraCtl op 41) must finish both chunk 0 and chunk 1. */
  uint64_t td0 = deck_arch_now_ns();
  deck_arch_flush(&async_inst, 1);
  double drain_ms = (double)(deck_arch_now_ns() - td0) / 1e6;

  struct deck_archive_stats st_after;
  deck_arch_get_stats(&async_inst, &st_after);
  assert(st_after.mode == 4);
  assert(st_after.misses == N_TOT);
  assert(st_after.hits == 0);
  assert(st_after.chunks == 2); /* 128 async + 64 drained */
  assert(st_after.pending == 0);
  assert(st_after.rotations == 2);
  assert(atomic_load_explicit(&async_inst.m4_inflight_atomic, memory_order_acquire) == 0);
  assert(atomic_load_explicit(&async_inst.m4_inflight_pipes, memory_order_acquire) == 0);
  assert(atomic_load_explicit(&async_inst.m4_async_flushes, memory_order_acquire) == 2);
  assert(count_files_with_suffix(async_inst.sub_dir, ".mtl4archive") == 2);
#if __has_feature(objc_arc)
  assert(weak_ser0 == nil && weak_comp0 == nil);
  assert(weak_ser1 == nil && weak_comp1 == nil);
#endif

  /* Compute non-boundary latency distribution vs chunk-128 boundary call latency. */
  double non_b[191];
  unsigned nb = 0;
  for (uint32_t i = 0; i < N_TOT; i++) {
    if (i != 127u) non_b[nb++] = pso_ms[i];
  }
  qsort(non_b, nb, sizeof(double), cmp_double_asc);
  double p50_ms = non_b[nb / 2];
  double p95_ms = non_b[(nb * 95) / 100];
  double boundary_ms = pso_ms[127];

  /* Calling thread must NOT incur a 260-326 ms synchronous serializeToURL stall at boundary 128. */
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
  assert(boundary_ms < 200.0);
#else
  assert(boundary_ms < 100.0);
#endif

  deck_arch_destroy(&async_inst, 0);

  /* Independent clean child process must achieve 192/192 warm hits with default chunk=128 + GPU verify. */
  double warm_child_ms = 0.0;
  uint64_t warm_child_kb = 0;
  spawn_warm_async_child_and_verify(self_exe, adir, BASE_OFF, &warm_child_ms, &warm_child_kb);

  printf("  [PASS] 5a: default chunk=128 async boundary: pso#128=%.2fms (non-boundary p50=%.2fms p95=%.2fms, "
         "inflight_at_128=%u chunks_at_128=%llu), total_build=%.1fms drain=%.2fms, "
         "warm_child=192/192 %.2fms (%lluKB) __weak=nil GPU verified!\n",
         boundary_ms, p50_ms, p95_ms, inflight_at_128, (unsigned long long)chunks_at_128,
         t_build_ns / 1e6, drain_ms, warm_child_ms, (unsigned long long)warm_child_kb);

  /* 5b: Direct MadeiraCtl op 41 drain on global singleton across async chunk boundary */
  struct deck_pipeline_archive *g = deck_arch_global();
  assert(atomic_load_explicit(&g->mode, memory_order_acquire) == 4);
  assert(g->chunk_limit == 128u);
#if __has_feature(objc_arc)
  __weak id weak_g_ser = DECK_ARCH_LOAD_ID(g->m4_serializer_ref);
  __weak id weak_g_comp = DECK_ARCH_LOAD_ID(g->m4_capture_comp_ref);
  assert(weak_g_ser != nil && weak_g_comp != nil);
#endif
  uint64_t g_chunks_before = 0;
  {
    struct deck_archive_stats gst0;
    deck_arch_get_stats(g, &gst0);
    g_chunks_before = gst0.chunks;
  }
  uint64_t g_flushes_before = atomic_load_explicit(&g->m4_async_flushes, memory_order_acquire);
  double g_boundary_ms = 0.0;
  for (uint32_t i = 0; i < 130u; i++) {
    uint64_t tp0 = deck_arch_now_ns();
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 25000u + i);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(g, dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil && err == nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
    if (i == 127u) g_boundary_ms = (double)(deck_arch_now_ns() - tp0) / 1e6;
  }
  assert(atomic_load_explicit(&g->m4_async_flushes, memory_order_acquire) >= g_flushes_before + 1u);
  uint64_t g_chunks_after = 0;
  assert(deck_arch_ctl_op41(&g_chunks_after) == 1);
  assert(g_chunks_after == g_chunks_before + 2u); /* 128 async + 2 drained by op 41 */
  assert(atomic_load_explicit(&g->m4_inflight_atomic, memory_order_acquire) == 0);
  {
    struct deck_archive_stats gst1;
    deck_arch_get_stats(g, &gst1);
    assert(gst1.pending == 0 && gst1.chunks == g_chunks_after);
  }
#if __has_feature(objc_arc)
  assert(weak_g_ser == nil && weak_g_comp == nil);
#endif
  printf("  [PASS] 5b: MadeiraCtl op 41 drained global async boundary (pso#128=%.2fms, chunks=%llu->%llu, "
         "inflight=0, __weak=nil)\n",
         g_boundary_ms, (unsigned long long)g_chunks_before, (unsigned long long)g_chunks_after);

  /* 5c: Multi-thread async flush backpressure (max_inflight=1, chunk=8) + pressure=3 compile-only guard */
  char bpdir[1024];
  snprintf(bpdir, sizeof bpdir, "%s/m4-async-bp", root_tmp);
  setenv("MADEIRA_ARCH_CHUNK", "8", 1);
  setenv("MADEIRA_ARCH_MAX_INFLIGHT", "1", 1);
  setenv("MADEIRA_ARCH_COMPILER_ROTATE", "64", 1);

  struct deck_pipeline_archive bp;
  deck_arch_init(&bp);
  assert(deck_arch_set_dir(&bp, bpdir) == 1);
  deck_arch_ensure_loaded(&bp, dev);
  assert(bp.chunk_limit == 8u && bp.m4_max_inflight == 1u);

  pthread_t th[6];
  struct m4_bp_ctx ctx[6];
  for (unsigned t = 0; t < 6; t++) {
    ctx[t].inst = &bp;
    ctx[t].dev = dev;
    ctx[t].lib = lib;
    ctx[t].tid = t;
    ctx[t].count = 20;
    ctx[t].base_offset = 30000u;
    assert(pthread_create(&th[t], NULL, m4_backpressure_worker, &ctx[t]) == 0);
  }
  for (unsigned t = 0; t < 6; t++) pthread_join(th[t], NULL);
  deck_arch_flush(&bp, 1);

  struct deck_archive_stats st_bp;
  deck_arch_get_stats(&bp, &st_bp);
  assert(st_bp.mode == 4);
  assert(st_bp.hits + st_bp.misses == 6 * 20);
  assert(st_bp.pending == 0);
  assert(st_bp.chunks >= 4);
  assert(atomic_load_explicit(&bp.m4_inflight_atomic, memory_order_acquire) == 0);
  assert(atomic_load_explicit(&bp.m4_async_flushes, memory_order_acquire) >= 4);

  /* Pressure tier 3 emergency: flushes pending async & switches active slot to compile-only */
  setenv("MADEIRA_MEM_PRESSURE_OVERRIDE", "3", 1);
  @autoreleasepool {
    MTLComputePipelineDescriptor *cd = make_compute_desc(lib, 39000u);
    NSError *err = nil;
    id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&bp, dev, cd, MTLPipelineOptionNone, &err);
    assert(p != nil && err == nil);
    DECK_ARCH_OBJ_RELEASE(p);
    DECK_ARCH_OBJ_RELEASE(cd);
  }
  deck_arch_flush(&bp, 1);
  pthread_rwlock_rdlock(&bp.capture_lock);
  assert(bp.m4_serializer_ref == NULL && bp.m4_capture_comp_ref == NULL);
  assert(bp.m4_compile_comp_ref != NULL);
  pthread_rwlock_unlock(&bp.capture_lock);
  unsetenv("MADEIRA_MEM_PRESSURE_OVERRIDE");
  unsetenv("MADEIRA_ARCH_MAX_INFLIGHT");
  unsetenv("MADEIRA_ARCH_CHUNK");

  uint64_t bp_waits = atomic_load_explicit(&bp.m4_backpressure_waits, memory_order_relaxed);
  uint64_t bp_flushes = atomic_load_explicit(&bp.m4_async_flushes, memory_order_relaxed);
  deck_arch_destroy(&bp, 0);
  printf("  [PASS] 5c: 6-thread backpressure(max_inflight=1) + pressure=3 guard "
         "(async_flushes=%llu bp_waits=%llu chunks=%llu)\n",
         (unsigned long long)bp_flushes, (unsigned long long)bp_waits,
         (unsigned long long)st_bp.chunks);
}

struct w8_compile_ctx {
  struct deck_pipeline_archive *inst;
  id<MTLDevice> dev;
  id<MTLLibrary> lib;
  uint32_t tid;
  uint32_t count;
  uint32_t base_offset;
  _Atomic uint32_t *done_flag;
};

static void *w8_compile_worker(void *arg) {
  struct w8_compile_ctx *c = (struct w8_compile_ctx *)arg;
  for (uint32_t i = 0; i < c->count; i++) {
    @autoreleasepool {
      uint32_t seed = c->base_offset + c->tid * 100u + i;
      MTLComputePipelineDescriptor *cd = make_compute_desc(c->lib, seed);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(c->inst, c->dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil && err == nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
  }
  return NULL;
}

static void *w8_rotator_worker(void *arg) {
  struct w8_compile_ctx *c = (struct w8_compile_ctx *)arg;
  while (atomic_load_explicit(c->done_flag, memory_order_acquire) == 0) {
    deck_arch_m4_flush_ex(c->inst, 1, 0);
    if (@available(iOS 26.0, macOS 26.0, *)) {
      deck_arch_m4_rotate_compile_compiler(c->inst);
    }
    usleep(500);
  }
  return NULL;
}

static void run_wave8_lock_decouple_and_bloom_test(id<MTLDevice> dev, id<MTLLibrary> lib, const char *root_tmp) {
  printf("[Test 6] Wave 8 lock-free PSO compile + concurrent rotation + Bloom sidecar\n");
  char dir[1024];
  snprintf(dir, sizeof dir, "%s/m4-wave8-stress", root_tmp);
  setenv("MADEIRA_ARCH_CHUNK", "6", 1);
  setenv("MADEIRA_ARCH_MAX_INFLIGHT", "2", 1);
  setenv("MADEIRA_ARCH_COMPILER_ROTATE", "0", 1);
  unsetenv("MADEIRA_MEM_PRESSURE_OVERRIDE");

  struct deck_pipeline_archive inst;
  deck_arch_init(&inst);
  assert(deck_arch_set_dir(&inst, dir) == 1);
  deck_arch_ensure_loaded(&inst, dev);
  assert(atomic_load_explicit(&inst.mode, memory_order_acquire) == 4);

  const uint32_t N_THR = 4u, PER_THR = 16u;
  const uint32_t BASE = 41000u;
  _Atomic uint32_t done_flag = 0;
  pthread_t th[4], rot_th;
  struct w8_compile_ctx ctx[4], rctx;
  rctx.inst = &inst;
  rctx.dev = dev;
  rctx.lib = lib;
  rctx.tid = 99;
  rctx.count = 0;
  rctx.base_offset = BASE;
  rctx.done_flag = &done_flag;
  assert(pthread_create(&rot_th, NULL, w8_rotator_worker, &rctx) == 0);
  for (uint32_t t = 0; t < N_THR; t++) {
    ctx[t].inst = &inst;
    ctx[t].dev = dev;
    ctx[t].lib = lib;
    ctx[t].tid = t;
    ctx[t].count = PER_THR;
    ctx[t].base_offset = BASE;
    ctx[t].done_flag = &done_flag;
    assert(pthread_create(&th[t], NULL, w8_compile_worker, &ctx[t]) == 0);
  }
  for (uint32_t t = 0; t < N_THR; t++) pthread_join(th[t], NULL);
  atomic_store_explicit(&done_flag, 1, memory_order_release);
  pthread_join(rot_th, NULL);
  deck_arch_flush(&inst, 1);

  struct deck_archive_stats st1;
  deck_arch_get_stats(&inst, &st1);
  assert(st1.hits + st1.misses == (uint64_t)N_THR * PER_THR);
  assert(st1.pending == 0);
  assert(st1.chunks >= 1);
  unsigned n_arch = count_files_with_suffix(inst.sub_dir, ".mtl4archive");
  unsigned n_bloom = count_files_with_suffix(inst.sub_dir, ".bloom");
  assert(n_arch == st1.chunks);
  assert(n_bloom == st1.chunks);
  char saved_subdir[1280];
  snprintf(saved_subdir, sizeof saved_subdir, "%s", inst.sub_dir);
  deck_arch_destroy(&inst, 0);

  /* Reload into a fresh instance: Bloom sidecars must skip irrelevant chunks AND
   * still hit 100% of previously compiled PSOs (zero false negatives). */
  struct deck_pipeline_archive warm;
  deck_arch_init(&warm);
  assert(deck_arch_set_dir(&warm, dir) == 1);
  deck_arch_ensure_loaded(&warm, dev);
  struct deck_archive_stats st_w0;
  deck_arch_get_stats(&warm, &st_w0);
  assert(st_w0.chunks == n_arch);
  for (uint32_t t = 0; t < N_THR; t++) {
    for (uint32_t i = 0; i < PER_THR; i++) {
      @autoreleasepool {
        MTLComputePipelineDescriptor *cd = make_compute_desc(lib, BASE + t * 100u + i);
        NSError *err = nil;
        id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&warm, dev, cd, MTLPipelineOptionNone, &err);
        assert(p != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(p);
        DECK_ARCH_OBJ_RELEASE(cd);
      }
    }
  }
  struct deck_archive_stats st_w1;
  deck_arch_get_stats(&warm, &st_w1);
  assert(st_w1.hits == (uint64_t)N_THR * PER_THR && st_w1.misses == 0);
  /* Query a distinct descriptor key absent from every chunk: Bloom must skip all n_arch chunks. */
  uint64_t skips_before_miss = atomic_load_explicit(&warm.m4_bloom_skips, memory_order_relaxed);
  @autoreleasepool {
    MTLComputePipelineDescriptor *cd_miss = make_compute_desc(lib, BASE + 9999u);
    cd_miss.maxTotalThreadsPerThreadgroup = 256u;
    NSError *err = nil;
    id<MTLComputePipelineState> pm = deck_arch_new_compute_pso(&warm, dev, cd_miss, MTLPipelineOptionNone, &err);
    assert(pm != nil && err == nil);
    DECK_ARCH_OBJ_RELEASE(pm);
    DECK_ARCH_OBJ_RELEASE(cd_miss);
  }
  uint64_t skips_after_miss = atomic_load_explicit(&warm.m4_bloom_skips, memory_order_relaxed);
  uint64_t bloom_skips = skips_after_miss - skips_before_miss;
  assert(bloom_skips == n_arch);
  deck_arch_destroy(&warm, 0);

  /* Missing/corrupt .bloom sidecar must degrade safely (still 100% hits). */
  char b0[1600];
  snprintf(b0, sizeof b0, "%s/chunk-0000.bloom", saved_subdir);
  unlink(b0);
  struct deck_pipeline_archive deg;
  deck_arch_init(&deg);
  assert(deck_arch_set_dir(&deg, dir) == 1);
  deck_arch_ensure_loaded(&deg, dev);
  for (uint32_t i = 0; i < PER_THR; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, BASE + i);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&deg, dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil && err == nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
  }
  struct deck_archive_stats st_deg;
  deck_arch_get_stats(&deg, &st_deg);
  assert(st_deg.hits == PER_THR && st_deg.misses == 0);
  deck_arch_destroy(&deg, 0);

  unsetenv("MADEIRA_ARCH_CHUNK");
  unsetenv("MADEIRA_ARCH_MAX_INFLIGHT");
  unsetenv("MADEIRA_ARCH_COMPILER_ROTATE");
  printf("  [PASS] 6: 4-thread compile + concurrent flush/rotate (%llu chunks, %u bloom sidecars, "
         "warm hits=%llu/64, bloom_skips=%llu, missing-bloom fallback 16/16)\n",
         (unsigned long long)st1.chunks, n_bloom, (unsigned long long)st_w1.hits,
         (unsigned long long)bloom_skips);
}

struct w10_closing_ctx {
  struct deck_pipeline_archive *inst;
  dispatch_group_t ready;
  dispatch_group_t closed;
  _Atomic uint64_t *acquired;
  _Atomic uint64_t *null_after_close;
};

static void *w10_acquire_worker(void *arg) {
  struct w10_closing_ctx *c = (struct w10_closing_ctx *)arg;
  /* Start all four acquisition loops and the closer together. */
  dispatch_group_leave(c->ready);
  dispatch_group_wait(c->ready, DISPATCH_TIME_FOREVER);

  enum { attempts = 64 };
  for (int i = 0; i < attempts; i++) {
    /* Reserve the last attempt on each racing worker for the completed teardown. */
    if (i == attempts - 1) dispatch_group_wait(c->closed, DISPATCH_TIME_FOREVER);
    int was_closing = atomic_load_explicit(&c->inst->closing, memory_order_acquire);
    if (i == attempts - 1) assert(was_closing);
    struct deck_arch_m4_comp_slot *s = NULL;
    if (@available(iOS 26.0, macOS 26.0, *)) {
      s = deck_arch_m4_acquire_comp_slot(c->inst);
    }
    if (s) {
      assert(!was_closing);
      atomic_fetch_add_explicit(c->acquired, 1ull, memory_order_relaxed);
      deck_arch_m4_comp_slot_release(s);
    } else if (was_closing) {
      atomic_fetch_add_explicit(c->null_after_close, 1ull, memory_order_relaxed);
    }
  }
  return NULL;
}

static unsigned capture_loaded_conc_for_test(struct deck_pipeline_archive *inst, id<MTLDevice> dev) {
  fflush(stderr);
  int saved_fd = dup(STDERR_FILENO);
  assert(saved_fd >= 0);
  FILE *cap = tmpfile();
  assert(cap != NULL);
  assert(dup2(fileno(cap), STDERR_FILENO) >= 0);
  deck_arch_ensure_loaded(inst, dev);
  fflush(stderr);
  assert(dup2(saved_fd, STDERR_FILENO) >= 0);
  close(saved_fd);
  rewind(cap);
  char buf[2048];
  size_t n = fread(buf, 1, sizeof(buf) - 1, cap);
  fclose(cap);
  buf[n] = '\0';
  const char *p = strstr(buf, "load_conc=");
  assert(p != NULL);
  return (unsigned)strtoul(p + strlen("load_conc="), NULL, 10);
}

static void run_wave10_warmup_conc_and_closing_test(id<MTLDevice> dev, id<MTLLibrary> lib, const char *root_tmp) {
  printf("[Test 7] Wave 10 async warmup + LOAD_CONC=1/2/4 + closing race stress\n");
  char dir[1024];
  snprintf(dir, sizeof dir, "%s/m4-wave10", root_tmp);
  const uint32_t N_PSOS = 16u;
  const uint32_t BASE = 52000u;

  setenv("MADEIRA_ARCH_CHUNK", "4", 1);
  setenv("MADEIRA_ARCH_MAX_INFLIGHT", "2", 1);
  setenv("MADEIRA_ARCH_COMPILER_ROTATE", "0", 1);
  unsetenv("MADEIRA_MEM_PRESSURE_OVERRIDE");
  unsetenv("MADEIRA_ARCH_LOAD_CONC");
  unsetenv("MADEIRA_ARCH_ASYNC_WARMUP");

  /* 7a: Seed 4 chunks (16 compute PSOs, chunk=4). */
  struct deck_pipeline_archive seed;
  deck_arch_init(&seed);
  assert(deck_arch_set_dir_with_source(&seed, dir, 2) == 1);
  deck_arch_ensure_loaded(&seed, dev);
  assert(atomic_load_explicit(&seed.mode, memory_order_acquire) == 4);
  for (uint32_t i = 0; i < N_PSOS; i++) {
    @autoreleasepool {
      MTLComputePipelineDescriptor *cd = make_compute_desc(lib, BASE + i);
      NSError *err = nil;
      id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&seed, dev, cd, MTLPipelineOptionNone, &err);
      assert(p != nil && err == nil);
      DECK_ARCH_OBJ_RELEASE(p);
      DECK_ARCH_OBJ_RELEASE(cd);
    }
  }
  deck_arch_flush(&seed, 1);
  struct deck_archive_stats st_seed;
  deck_arch_get_stats(&seed, &st_seed);
  assert(st_seed.chunks == 4u && st_seed.pending == 0u);
  deck_arch_destroy(&seed, 0);

  /* 7b: Verify default MADEIRA_ARCH_LOAD_CONC == 2, explicit =2/4, and fallback =1. */
  const char *concs[4] = {NULL, "2", "4", "1"};
  const unsigned expect_conc[4] = {2u, 2u, 4u, 1u};
  for (int ci = 0; ci < 4; ci++) {
    if (concs[ci]) setenv("MADEIRA_ARCH_LOAD_CONC", concs[ci], 1);
    else unsetenv("MADEIRA_ARCH_LOAD_CONC");
    struct deck_pipeline_archive inst;
    deck_arch_init(&inst);
    assert(deck_arch_set_dir_with_source(&inst, dir, 2) == 1);
    unsigned got_conc = capture_loaded_conc_for_test(&inst, dev);
    assert(got_conc == expect_conc[ci]);
    struct deck_archive_stats st0;
    deck_arch_get_stats(&inst, &st0);
    assert(st0.mode == 4u && st0.chunks == 4u);
    for (uint32_t i = 0; i < N_PSOS; i++) {
      @autoreleasepool {
        MTLComputePipelineDescriptor *cd = make_compute_desc(lib, BASE + i);
        NSError *err = nil;
        id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&inst, dev, cd, MTLPipelineOptionNone, &err);
        assert(p != nil && err == nil);
        DECK_ARCH_OBJ_RELEASE(p);
        DECK_ARCH_OBJ_RELEASE(cd);
      }
    }
    struct deck_archive_stats st1;
    deck_arch_get_stats(&inst, &st1);
    assert(st1.hits == N_PSOS && st1.misses == 0u);
    deck_arch_destroy(&inst, 0);
  }
  printf("  [PASS] 7b: MADEIRA_ARCH_LOAD_CONC default=2, explicit=2/4, fallback=1 all loaded 4 chunks with 16/16 warm hits\n");

  /* 7c: dir_source == 1 (DXMT auto-init) must NOT schedule async warmup. */
  setenv("MADEIRA_ARCH_ASYNC_WARMUP", "1", 1);
  setenv("MADEIRA_ARCH_LOAD_CONC", "2", 1);
  {
    struct deck_pipeline_archive auto_inst;
    deck_arch_init(&auto_inst);
    assert(deck_arch_set_dir_with_source(&auto_inst, dir, 1) == 1);
    assert(deck_arch_maybe_async_warmup(&auto_inst, dev) == 0);
    assert(atomic_load_explicit(&auto_inst.loaded, memory_order_acquire) == 0);
    assert(atomic_load_explicit(&auto_inst.warmup_scheduled, memory_order_acquire) == 0);
    deck_arch_destroy(&auto_inst, 0);
  }

  /* 7d: MADEIRA_ARCH_ASYNC_WARMUP=0 disables warmup even when dir_source == 2. */
  setenv("MADEIRA_ARCH_ASYNC_WARMUP", "0", 1);
  {
    struct deck_pipeline_archive off_inst;
    deck_arch_init(&off_inst);
    assert(deck_arch_set_dir_with_source(&off_inst, dir, 2) == 1);
    assert(deck_arch_maybe_async_warmup(&off_inst, dev) == 0);
    assert(atomic_load_explicit(&off_inst.loaded, memory_order_acquire) == 0);
    deck_arch_destroy(&off_inst, 0);
  }

  /* 7e: One-shot async warmup + immediate destroy drain (stress x8 iterations). */
  setenv("MADEIRA_ARCH_ASYNC_WARMUP", "1", 1);
  for (int it = 0; it < 8; it++) {
    struct deck_pipeline_archive w_inst;
    deck_arch_init(&w_inst);
    assert(deck_arch_set_dir_with_source(&w_inst, dir, 2) == 1);
    assert(deck_arch_maybe_async_warmup(&w_inst, dev) == 1);
    assert(deck_arch_maybe_async_warmup(&w_inst, dev) == 0); /* strictly one-shot */
    if (it == 7) {
      /* Wait for warmup to complete and verify 16/16 warm hits. */
      uint64_t t0 = deck_arch_now_ns();
      while (atomic_load_explicit(&w_inst.loaded, memory_order_acquire) != 2 &&
             (deck_arch_now_ns() - t0) < 5000000000ull) {
        usleep(500);
      }
      assert(atomic_load_explicit(&w_inst.loaded, memory_order_acquire) == 2);
      struct deck_archive_stats wst;
      deck_arch_get_stats(&w_inst, &wst);
      assert(wst.mode == 4u && wst.chunks == 4u);
      for (uint32_t i = 0; i < N_PSOS; i++) {
        @autoreleasepool {
          MTLComputePipelineDescriptor *cd = make_compute_desc(lib, BASE + i);
          NSError *err = nil;
          id<MTLComputePipelineState> p = deck_arch_new_compute_pso(&w_inst, dev, cd, MTLPipelineOptionNone, &err);
          assert(p != nil && err == nil);
          DECK_ARCH_OBJ_RELEASE(p);
          DECK_ARCH_OBJ_RELEASE(cd);
        }
      }
      deck_arch_get_stats(&w_inst, &wst);
      assert(wst.hits == N_PSOS && wst.misses == 0u);
    }
    /* Immediate destroy on it=0..6 must drain warmup cleanly without UAF/leak. */
    deck_arch_destroy(&w_inst, 0);
  }
  printf("  [PASS] 7c-7e: async warmup gated on dir_source==2 + env fallback + 7x immediate destroy + 16/16 warm hit\n");

  /* 7f: deck_arch_m4_acquire_comp_slot closing race (D1-P2). */
  for (int trial = 0; trial < 8; trial++) {
    struct deck_pipeline_archive c_inst;
    deck_arch_init(&c_inst);
    assert(deck_arch_set_dir_with_source(&c_inst, dir, 2) == 1);
    deck_arch_ensure_loaded(&c_inst, dev);

    /* Detach slots so workers enter the unlocked create + second-lock path. */
    pthread_rwlock_wrlock(&c_inst.capture_lock);
    struct deck_arch_m4_comp_slot *old_cap = c_inst.m4_cap_slot;
    struct deck_arch_m4_comp_slot *old_comp = c_inst.m4_comp_slot;
    if (old_cap) atomic_store_explicit(&old_cap->detached, 1, memory_order_release);
    if (old_comp) atomic_store_explicit(&old_comp->detached, 1, memory_order_release);
    c_inst.m4_cap_slot = NULL;
    c_inst.m4_comp_slot = NULL;
    deck_arch_m4_sync_mirrors_locked(&c_inst);
    pthread_rwlock_unlock(&c_inst.capture_lock);
    deck_arch_m4_comp_slot_wait_and_destroy(old_cap);
    deck_arch_m4_comp_slot_wait_and_destroy(old_comp);

    _Atomic uint64_t acquired = 0, null_after_close = 0;
    struct w10_closing_ctx ctx = { &c_inst, dispatch_group_create(), dispatch_group_create(),
                                  &acquired, &null_after_close };
    enum { workers = 4 };
    pthread_t th[workers];
    dispatch_group_enter(ctx.closed);
    for (int t = 0; t < workers; t++) dispatch_group_enter(ctx.ready);
    for (int t = 0; t < workers; t++)
      assert(pthread_create(&th[t], NULL, w10_acquire_worker, &ctx) == 0);
    dispatch_group_wait(ctx.ready, DISPATCH_TIME_FOREVER);

    atomic_store_explicit(&c_inst.closing, 1, memory_order_release);
    pthread_rwlock_wrlock(&c_inst.capture_lock);
    old_cap = c_inst.m4_cap_slot;
    old_comp = c_inst.m4_comp_slot;
    if (old_cap) atomic_store_explicit(&old_cap->detached, 1, memory_order_release);
    if (old_comp) atomic_store_explicit(&old_comp->detached, 1, memory_order_release);
    c_inst.m4_cap_slot = NULL;
    c_inst.m4_comp_slot = NULL;
    deck_arch_m4_sync_mirrors_locked(&c_inst);
    pthread_rwlock_unlock(&c_inst.capture_lock);
    deck_arch_m4_comp_slot_wait_and_destroy(old_cap);
    deck_arch_m4_comp_slot_wait_and_destroy(old_comp);
    /* RT-3: mirror deck_arch_destroy releasing device_ref while workers may still be
     * creating a compile-only compiler after releasing capture_lock. */
    DECK_ARCH_RELEASE_VOID(c_inst.device_ref);
    dispatch_group_leave(ctx.closed);

    for (int t = 0; t < workers; t++) pthread_join(th[t], NULL);
    DECK_ARCH_OBJ_RELEASE(ctx.ready);
    DECK_ARCH_OBJ_RELEASE(ctx.closed);
    /* After closing == 1 and slot teardown, no worker may install a fresh slot or acquire one. */
    pthread_rwlock_rdlock(&c_inst.capture_lock);
    assert(c_inst.m4_cap_slot == NULL && c_inst.m4_comp_slot == NULL);
    pthread_rwlock_unlock(&c_inst.capture_lock);
    if (@available(iOS 26.0, macOS 26.0, *)) {
      assert(deck_arch_m4_acquire_comp_slot(&c_inst) == NULL);
    }
    assert(atomic_load_explicit(&null_after_close, memory_order_relaxed) > 0ull);
    deck_arch_destroy(&c_inst, 0);
  }

  unsetenv("MADEIRA_ARCH_LOAD_CONC");
  unsetenv("MADEIRA_ARCH_ASYNC_WARMUP");
  unsetenv("MADEIRA_ARCH_CHUNK");
  unsetenv("MADEIRA_ARCH_MAX_INFLIGHT");
  unsetenv("MADEIRA_ARCH_COMPILER_ROTATE");
  printf("  [PASS] 7f: deck_arch_m4_acquire_comp_slot closing race (8x4 threads, 0 leaked slots, NULL after close)\n");
}

#endif /* !DECK_LIBSHARE_ONLY */

int main(int argc, char **argv) {
  (void)argc;
  (void)argv;
  @autoreleasepool {
#ifndef DECK_LIBSHARE_ONLY
    if (argc >= 3 && strcmp(argv[1], "--warm-child") == 0) {
      return run_warm_child_probe(argv[2]);
    }
    if (argc >= 4 && strcmp(argv[1], "--warm-child-async") == 0) {
      return run_warm_async_child_probe(argv[2], (uint32_t)strtoul(argv[3], NULL, 10));
    }
    if (argc >= 2 && strcmp(argv[1], "--ownership-only") == 0) {
      id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
      assert(dev != nil);
      check_archive_function_ownership(dev);
      DECK_ARCH_OBJ_RELEASE(dev);
      return 0;
    }
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    assert(dev != nil);
    printf("DeckArchiveTest running on %s\n", dev.name.UTF8String);

    char tmp_tmpl[] = "/tmp/deck-archive-test-XXXXXX";
    char *root_tmp = mkdtemp(tmp_tmpl);
    assert(root_tmp != NULL);

    id<MTLLibrary> lib = load_test_library(dev, root_tmp);
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
    char mlib_path[1024];
    snprintf(mlib_path, sizeof mlib_path, "%s/deck_test.metallib", root_tmp);
    if (access(mlib_path, R_OK) == 0) setenv("DECK_TEST_METALLIB", mlib_path, 0);
#endif

    check_archive_function_ownership(dev);
    run_metal4_persistence_test(argv[0], dev, lib, root_tmp);
    run_metal3_fallback_test(dev, lib, root_tmp);
    run_concurrency_rotation_cap_and_ctl_tests(dev, lib, root_tmp);
    run_async_chunk_boundary_test(argv[0], dev, lib, root_tmp);
    run_wave8_lock_decouple_and_bloom_test(dev, lib, root_tmp);
    run_wave10_warmup_conc_and_closing_test(dev, lib, root_tmp);

    DECK_ARCH_OBJ_RELEASE(lib);
    DECK_ARCH_OBJ_RELEASE(dev);
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:root_tmp] error:NULL];
#endif

#if defined(DECK_WITH_LIBSHARE) || defined(DECK_LIBSHARE_ONLY)
    run_libshare_tests();
#endif

    printf("ALL DeckArchiveTest CHECKS PASSED!\n");
  }
  return 0;
}
