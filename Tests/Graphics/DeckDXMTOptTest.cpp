/* SPDX-License-Identifier: GPL-3.0-only
 * Host-side C++20 unit tests (ASan + UBSan) for GLaDiOS DXMT optimizations:
 *   1. Real GPU timestamp conversion, monotonicity, and Disjoint detection.
 *   2. iOS memory-adaptive RingBumpState tiering, hysteresis, and eviction.
 *   3. Strictly guarded MTLStorageModeMemoryless admission & pass contract.
 *   4. Safe StoreActionDontCare / MultisampleResolve & DiscardView boundaries.
 *   5. Per-encoder residency mask normalization & delta emission.
 */
#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <deque>
#include <limits>
#include <vector>

#ifdef DXMT_OPT_POLICY_PATH
#include DXMT_OPT_POLICY_PATH
#else
#include "../../Runtime/Graphics/DeckDXMTOptPolicy.hpp"
#endif

namespace {

using namespace dxmt::opt;

void test_gpu_timestamps() {
  // Exact conversion & rounding at 1 GHz.
  {
    auto r = ConvertGpuSecondsPairToNs(10.0, 10.0045);
    assert(r.valid && !r.disjoint);
    assert(r.start_ns == 10'000'000'000ull);
    assert(r.end_ns == 10'004'500'000ull);
    assert(r.end_ns - r.start_ns == 4'500'000ull);
  }

  // Invalid / non-finite / negative / zero / overflow inputs safely fail.
  {
    const double nan = std::numeric_limits<double>::quiet_NaN();
    const double inf = std::numeric_limits<double>::infinity();
    assert(!ConvertGpuSecondsPairToNs(0.0, 0.0).valid);
    assert(!ConvertGpuSecondsPairToNs(nan, 1.0).valid);
    assert(!ConvertGpuSecondsPairToNs(1.0, nan).valid);
    assert(!ConvertGpuSecondsPairToNs(inf, 2.0).valid);
    assert(!ConvertGpuSecondsPairToNs(1.0, -inf).valid);
    assert(!ConvertGpuSecondsPairToNs(-0.5, 1.0).valid);
    assert(!ConvertGpuSecondsPairToNs(1.0, -0.1).valid);
    assert(!ConvertGpuSecondsPairToNs(2.0e10, 2.0e10 + 1.0).valid);
  }

  // Zero start with valid positive end clamps start = end without false disjoint.
  {
    auto r = ConvertGpuSecondsPairToNs(0.0, 5.25);
    assert(r.valid && !r.disjoint);
    assert(r.start_ns == 5'250'000'000ull);
    assert(r.end_ns == 5'250'000'000ull);
  }

  // Inverted end < start clamps end = start AND marks disjoint.
  {
    auto r = ConvertGpuSecondsPairToNs(5.5, 5.1);
    assert(r.valid && r.disjoint);
    assert(r.start_ns == 5'500'000'000ull);
    assert(r.end_ns == 5'500'000'000ull);
  }

  // Positive start with zero end marks disjoint and clamps.
  {
    auto r = ConvertGpuSecondsPairToNs(3.0, 0.0);
    assert(r.valid && r.disjoint);
    assert(r.start_ns == 3'000'000'000ull);
    assert(r.end_ns == 3'000'000'000ull);
  }

  // Tracker: startup fallback returns 0 before any valid sample, no fake disjoint.
  GpuTimestampTracker tracker;
  {
    uint64_t ts = 12345;
    assert(!tracker.QueryTimestamp(0, TimestampSamplePoint::End, ts));
    assert(ts == 0);
    tracker.RecordChunk(1, 0.0, 0.0, false, false);
    assert(!tracker.QueryTimestamp(1, TimestampSamplePoint::End, ts));
    assert(ts == 0);
    auto dj = tracker.QueryDisjoint(1, 1, false);
    assert(dj.frequency == kGpuTimestampFrequencyHz && !dj.disjoint);
  }

  // Normal monotonic sequence + slight GPU overlap (must never underflow).
  tracker.RecordChunk(2, 100.000, 100.005, true, false);
  tracker.RecordChunk(3, 100.004, 100.009, true, false); // slight 1ms overlap < 10ms backstep
  tracker.RecordChunk(4, 100.010, 100.012, true, false);
  {
    uint64_t s2 = 0, e2 = 0, s3 = 0, e3 = 0, s4 = 0, e4 = 0;
    assert(tracker.QueryTimestamp(2, TimestampSamplePoint::Start, s2));
    assert(tracker.QueryTimestamp(2, TimestampSamplePoint::End, e2));
    assert(tracker.QueryTimestamp(3, TimestampSamplePoint::Start, s3));
    assert(tracker.QueryTimestamp(3, TimestampSamplePoint::End, e3));
    assert(tracker.QueryTimestamp(4, TimestampSamplePoint::Start, s4));
    assert(tracker.QueryTimestamp(4, TimestampSamplePoint::End, e4));
    assert(s2 == 100'000'000'000ull && e2 == 100'005'000'000ull);
    // Clamped monotonic across overlap so s3 >= e2 (zero unsigned underflow).
    assert(s3 == e2);
    assert(e3 == 100'009'000'000ull);
    assert(s4 == 100'010'000'000ull && e4 == 100'012'000'000ull);
    assert(s2 <= e2 && e2 <= s3 && s3 <= e3 && e3 <= s4 && s4 <= e4);

    auto dj = tracker.QueryDisjoint(2, 4, false);
    assert(dj.frequency == kGpuTimestampFrequencyHz && !dj.disjoint);
  }

  // Large backward jump (> 10 ms) triggers disjoint inside its bracket only,
  // while still keeping timestamps monotonically non-decreasing.
  tracker.RecordChunk(5, 50.000, 50.002, true, false);
  tracker.RecordChunk(6, 100.020, 100.025, true, false);
  {
    uint64_t e4 = 0, s5 = 0, e5 = 0, s6 = 0, e6 = 0;
    assert(tracker.QueryTimestamp(4, TimestampSamplePoint::End, e4));
    assert(tracker.QueryTimestamp(5, TimestampSamplePoint::Start, s5));
    assert(tracker.QueryTimestamp(5, TimestampSamplePoint::End, e5));
    assert(tracker.QueryTimestamp(6, TimestampSamplePoint::Start, s6));
    assert(tracker.QueryTimestamp(6, TimestampSamplePoint::End, e6));
    assert(s5 >= e4 && e5 >= s5 && s6 >= e5 && e6 >= s6);
    assert(tracker.DisjointEpoch() == 1);

    assert(!tracker.QueryDisjoint(2, 4, false).disjoint);
    assert(tracker.QueryDisjoint(4, 5, false).disjoint);
    assert(tracker.QueryDisjoint(5, 6, false).disjoint);
    assert(!tracker.QueryDisjoint(6, 6, false).disjoint);
    assert(tracker.QueryDisjoint(6, 6, true).disjoint); // device_error always disjoint
  }

  // Ring wrap (> 512 chunks) preserves monotonic latest fallback & disjoint conservatism.
  for (uint64_t seq = 7; seq <= 600; ++seq) {
    double base = 101.0 + double(seq) * 0.002;
    tracker.RecordChunk(seq, base, base + 0.001, true, false);
  }
  {
    uint64_t evicted = 0;
    assert(!tracker.QueryTimestamp(2, TimestampSamplePoint::End, evicted));
    assert(evicted == tracker.LatestTimestampNs() && evicted > 0);
    // Evicted bracket with nonzero disjoint_epoch conservatively reports disjoint.
    assert(tracker.QueryDisjoint(2, 4, false).disjoint);
    // Recent clean bracket reports non-disjoint.
    assert(!tracker.QueryDisjoint(550, 600, false).disjoint);
  }

  std::puts("PASS test_gpu_timestamps");
}

void test_ring_adaptive_policy() {
  // Tier transitions & hysteresis.
  assert(NextRingMemoryTier(RingMemoryTier::High, -1) == RingMemoryTier::High);
  assert(NextRingMemoryTier(RingMemoryTier::High, -2) == RingMemoryTier::High);
  assert(NextRingMemoryTier(RingMemoryTier::High, 3000) == RingMemoryTier::High);
  assert(NextRingMemoryTier(RingMemoryTier::High, 2048) == RingMemoryTier::High);
  assert(NextRingMemoryTier(RingMemoryTier::High, 2047) == RingMemoryTier::Medium);

  // Hysteresis prevents flapping between 2048..2303 MB.
  assert(NextRingMemoryTier(RingMemoryTier::Medium, 2100) == RingMemoryTier::Medium);
  assert(NextRingMemoryTier(RingMemoryTier::Medium, 2303) == RingMemoryTier::Medium);
  assert(NextRingMemoryTier(RingMemoryTier::Medium, 2304) == RingMemoryTier::High);

  // Drop into Low below 1024 MB (including measured 0 MB).
  assert(NextRingMemoryTier(RingMemoryTier::Medium, 1024) == RingMemoryTier::Medium);
  assert(NextRingMemoryTier(RingMemoryTier::Medium, 1023) == RingMemoryTier::Low);
  assert(NextRingMemoryTier(RingMemoryTier::High, 0) == RingMemoryTier::Low);

  // Hysteresis prevents flapping between 1024..1279 MB.
  assert(NextRingMemoryTier(RingMemoryTier::Low, 1024) == RingMemoryTier::Low);
  assert(NextRingMemoryTier(RingMemoryTier::Low, 1279) == RingMemoryTier::Low);
  assert(NextRingMemoryTier(RingMemoryTier::Low, 1280) == RingMemoryTier::Medium);
  assert(NextRingMemoryTier(RingMemoryTier::Low, 2400) == RingMemoryTier::High);

  // Block sizes: 64-bit iOS (32 MB natural), 32-bit i386 (8 MB natural), small rings (4MB/2MB/4KB).
  constexpr size_t k32M = 32u << 20;
  constexpr size_t k16M = 16u << 20;
  constexpr size_t k8M = 8u << 20;
  constexpr size_t k4M = 4u << 20;
  constexpr size_t k2M = 2u << 20;
  constexpr size_t k4K = 4u << 10;

  assert(EffectiveRingBlockSize(k32M, RingMemoryTier::High, false, true, true) == k16M);
  assert(EffectiveRingBlockSize(k32M, RingMemoryTier::Medium, false, true, true) == k8M);
  assert(EffectiveRingBlockSize(k32M, RingMemoryTier::Low, false, true, true) == k4M);

  // 32-bit natural 8 MB never grows in High tier, shrinks to 4 MB in Low.
  assert(EffectiveRingBlockSize(k8M, RingMemoryTier::High, false, true, false) == k8M);
  assert(EffectiveRingBlockSize(k8M, RingMemoryTier::Medium, false, true, false) == k8M);
  assert(EffectiveRingBlockSize(k8M, RingMemoryTier::Low, false, true, false) == k4M);

  // Smaller rings never grow above their natural size.
  for (auto tier : {RingMemoryTier::High, RingMemoryTier::Medium, RingMemoryTier::Low}) {
    assert(EffectiveRingBlockSize(k4M, tier, false, true, true) == k4M);
    assert(EffectiveRingBlockSize(k2M, tier, false, true, true) == k2M);
    assert(EffectiveRingBlockSize(k4K, tier, false, true, true) == k4K);
  }

  // Explicit DXMT_SMALL_RINGS override takes precedence for blocks > 4 MB.
  assert(EffectiveRingBlockSize(k32M, RingMemoryTier::High, true, true, true) == k4M);
  assert(EffectiveRingBlockSize(k32M, RingMemoryTier::High, true, false, true) == k4M);
  assert(EffectiveRingBlockSize(k2M, RingMemoryTier::High, true, true, true) == k2M);

  // Adaptive opt-out restores upstream 32 MB / 300 commits.
  assert(EffectiveRingBlockSize(k32M, RingMemoryTier::Low, false, false, true) == k32M);
  assert(EffectiveRingBlockLifetime(RingMemoryTier::Low, false) == 300);

  // Lifetimes and oversize retention.
  assert(EffectiveRingBlockLifetime(RingMemoryTier::High, true) == 120);
  assert(EffectiveRingBlockLifetime(RingMemoryTier::Medium, true) == 60);
  assert(EffectiveRingBlockLifetime(RingMemoryTier::Low, true) == 30);
  assert(AllowReusableOversize(RingMemoryTier::High, true));
  assert(AllowReusableOversize(RingMemoryTier::Medium, true));
  assert(!AllowReusableOversize(RingMemoryTier::Low, true));
  assert(AllowReusableOversize(RingMemoryTier::Low, false));

  // Simulate RingBumpState convergence across High -> Low pressure drop.
  struct SimBlock {
    size_t total_size;
    uint64_t last_used;
    uint64_t ttl;
  };
  std::deque<SimBlock> fifo;
  RingMemoryTier tier = RingMemoryTier::High;
  auto free_blocks = [&](uint64_t coherent_id) {
    const size_t target_size = EffectiveRingBlockSize(k32M, tier, false, true, true);
    const size_t lifetime = EffectiveRingBlockLifetime(tier, true);
    while (!fifo.empty()) {
      auto &front = fifo.front();
      if (front.last_used > coherent_id)
        break;
      const bool expired = (coherent_id - front.last_used) > lifetime || front.ttl > lifetime;
      const bool adhoc = front.total_size != target_size;
      if (expired || adhoc) {
        fifo.pop_front();
        continue;
      }
      front.ttl++;
      break;
    }
  };
  auto total_bytes = [&]() {
    size_t sum = 0;
    for (const auto &b : fifo)
      sum += b.total_size;
    return sum;
  };

  // Start in High tier: allocate 4 x 16 MB = 64 MB.
  for (uint64_t seq = 1; seq <= 4; ++seq) {
    fifo.push_back({EffectiveRingBlockSize(k32M, tier, false, true, true), seq, 0});
  }
  assert(total_bytes() == 64u << 20);

  // Headroom drops to 512 MB (Low tier) at seq 5.
  tier = NextRingMemoryTier(tier, 512);
  assert(tier == RingMemoryTier::Low);
  fifo.push_back({EffectiveRingBlockSize(k32M, tier, false, true, true), 5, 0});
  assert(fifo.back().total_size == k4M);

  // Once GPU completes through seq 5, all four stale 16 MB blocks are immediately reclaimed
  // as adhoc mismatches, leaving only the single 4 MB block!
  free_blocks(5);
  assert(fifo.size() == 1 && total_bytes() == k4M);

  // After 31 idle commits (lifetime = 30), even the last idle 4 MB block is reclaimed -> 0 bytes!
  for (uint64_t seq = 6; seq <= 36; ++seq)
    free_blocks(seq);
  assert(fifo.empty() && total_bytes() == 0);

  std::puts("PASS test_ring_adaptive_policy");
}

void test_memoryless_safety_matrix() {
  auto make_base_dsv = []() {
    MemorylessCandidateInput in{};
    in.is_ios = true;
    in.supports_apple_tbdr = true;
    in.enabled = true;
    in.is_texture_2d = true;
    in.is_default_usage = true;
    in.has_initial_data = false;
    in.bind_flags = kBindDepthStencil;
    in.cpu_access_flags = 0;
    in.misc_flags = 0;
    in.mip_levels = 1;
    in.array_size = 1;
    in.sample_count = 1;
    in.metal_usage = kMetalUsageRenderTargetOnly;
    return in;
  };

  // Positive: pure 1x/4x DSV and pure 2x/4x/8x MSAA RT.
  {
    auto dsv1x = make_base_dsv();
    assert(IsMemorylessCandidate(dsv1x));
    auto dsv4x = dsv1x;
    dsv4x.sample_count = 4;
    assert(IsMemorylessCandidate(dsv4x));

    auto msaa_rt = make_base_dsv();
    msaa_rt.bind_flags = kBindRenderTarget;
    msaa_rt.sample_count = 4;
    assert(IsMemorylessCandidate(msaa_rt));
    msaa_rt.sample_count = 2;
    assert(IsMemorylessCandidate(msaa_rt));
  }

  // Negative: every single unsafe flag/dimension/environment MUST be rejected.
  {
    // SRV forbidden on both DSV and MSAA RT.
    auto t = make_base_dsv();
    t.bind_flags = kBindDepthStencil | kBindShaderResource;
    assert(!IsMemorylessCandidate(t));

    t = make_base_dsv();
    t.bind_flags = kBindRenderTarget | kBindShaderResource;
    t.sample_count = 4;
    assert(!IsMemorylessCandidate(t));

    // UAV forbidden.
    t = make_base_dsv();
    t.bind_flags = kBindRenderTarget | kBindUnorderedAccess;
    t.sample_count = 4;
    assert(!IsMemorylessCandidate(t));

    // Single-sample RT forbidden (can be read/copied/presented).
    t = make_base_dsv();
    t.bind_flags = kBindRenderTarget;
    t.sample_count = 1;
    assert(!IsMemorylessCandidate(t));

    // Combined RT + DSV forbidden.
    t = make_base_dsv();
    t.bind_flags = kBindRenderTarget | kBindDepthStencil;
    assert(!IsMemorylessCandidate(t));

    // CPU access forbidden.
    t = make_base_dsv();
    t.cpu_access_flags = 0x10000u; // WRITE
    assert(!IsMemorylessCandidate(t));
    t.cpu_access_flags = 0x20000u; // READ
    assert(!IsMemorylessCandidate(t));

    // Shared / cube / mipgen / tiled MiscFlags forbidden.
    for (uint32_t misc : {0x1u, 0x2u, 0x4u, 0x10u, 0x100u, 0x800u, 0x40000u}) {
      t = make_base_dsv();
      t.misc_flags = misc;
      assert(!IsMemorylessCandidate(t));
    }

    // Non-DEFAULT usage (Staging / Dynamic / Immutable) forbidden.
    t = make_base_dsv();
    t.is_default_usage = false;
    assert(!IsMemorylessCandidate(t));

    // Initial data forbidden.
    t = make_base_dsv();
    t.has_initial_data = true;
    assert(!IsMemorylessCandidate(t));

    // Multi-mip, array, non-2D, zero sample count forbidden.
    t = make_base_dsv();
    t.mip_levels = 2;
    assert(!IsMemorylessCandidate(t));
    t = make_base_dsv();
    t.array_size = 2;
    assert(!IsMemorylessCandidate(t));
    t = make_base_dsv();
    t.is_texture_2d = false;
    assert(!IsMemorylessCandidate(t));
    t = make_base_dsv();
    t.sample_count = 0;
    assert(!IsMemorylessCandidate(t));

    // Extra Metal usages (ShaderRead=1, ShaderWrite=2, PixelFormatView=16, Atomic=32) forbidden.
    for (uint32_t usage : {0u, 1u, 2u, 4u | 1u, 4u | 2u, 4u | 16u, 4u | 32u}) {
      t = make_base_dsv();
      t.metal_usage = usage;
      assert(!IsMemorylessCandidate(t));
    }

    // Platform & toggle guards.
    t = make_base_dsv();
    t.is_ios = false;
    assert(!IsMemorylessCandidate(t));
    t = make_base_dsv();
    t.supports_apple_tbdr = false;
    assert(!IsMemorylessCandidate(t));
    t = make_base_dsv();
    t.enabled = false;
    assert(!IsMemorylessCandidate(t));
  }

  // Exhaustive 3 x 5 x 2 = 30 render-pass contract matrix (cross-encoder Load/Store guard).
  const AttachmentLoad loads[] = {AttachmentLoad::DontCare, AttachmentLoad::Load, AttachmentLoad::Clear};
  const AttachmentStore stores[] = {
      AttachmentStore::DontCare, AttachmentStore::Store, AttachmentStore::MultisampleResolve,
      AttachmentStore::StoreAndMultisampleResolve, AttachmentStore::Unknown
  };
  int allowed_count = 0;
  for (auto load : loads) {
    for (auto store : stores) {
      for (bool has_resolve : {false, true}) {
        const bool ok = ValidateMemorylessRenderPassUsage(load, store, has_resolve);
        const bool expected =
            (load != AttachmentLoad::Load) &&
            (store == AttachmentStore::DontCare ||
             (store == AttachmentStore::MultisampleResolve && has_resolve));
        assert(ok == expected);
        if (ok)
          ++allowed_count;
      }
    }
  }
  // Exact 6 legal combinations: (DontCare|Clear) x {(DontCare, F/T), (MultisampleResolve, T)}.
  assert(allowed_count == 6);

  // Materialization zero-init guard.
  assert(NeedsZeroInitOnMaterialize(AttachmentLoad::Load, false));
  assert(NeedsZeroInitOnMaterialize(AttachmentLoad::Clear, true));
  assert(!NeedsZeroInitOnMaterialize(AttachmentLoad::Clear, false));
  assert(!NeedsZeroInitOnMaterialize(AttachmentLoad::DontCare, false));

  std::puts("PASS test_memoryless_safety_matrix");
}

void test_store_action_and_discard_boundaries() {
  // IsFullViewDiscard boundaries.
  assert(IsFullViewDiscard(0, 0, 0, 0, 0, 1920, 1080));
  assert(IsFullViewDiscard(1, 0, 0, 1920, 1080, 1920, 1080));
  assert(IsFullViewDiscard(1, 0, 0, 2048, 2048, 1920, 1080));
  assert(!IsFullViewDiscard(1, 1, 0, 1920, 1080, 1920, 1080));   // non-zero left
  assert(!IsFullViewDiscard(1, 0, 1, 1920, 1080, 1920, 1080));   // non-zero top
  assert(!IsFullViewDiscard(1, 0, 0, 1919, 1080, 1920, 1080));   // partial width
  assert(!IsFullViewDiscard(1, 0, 0, 1920, 1079, 1920, 1080));   // partial height
  assert(!IsFullViewDiscard(1, 0, 0, -1, 1080, 1920, 1080));     // negative right
  assert(!IsFullViewDiscard(1, 0, 0, 1920, -1, 1920, 1080));     // negative bottom
  assert(!IsFullViewDiscard(2, 0, 0, 1920, 1080, 1920, 1080));   // multiple rects
  assert(!IsFullViewDiscard(1, 0, 0, 1920, 1080, 0, 1080));      // zero dimension

  // DemoteStoreActionOnOverwrite preserves MSAA resolve target!
  assert(DemoteStoreActionOnOverwrite(AttachmentStore::Store, false) == AttachmentStore::DontCare);
  assert(DemoteStoreActionOnOverwrite(AttachmentStore::Store, true) == AttachmentStore::DontCare);
  assert(DemoteStoreActionOnOverwrite(AttachmentStore::StoreAndMultisampleResolve, true) ==
         AttachmentStore::MultisampleResolve);
  assert(DemoteStoreActionOnOverwrite(AttachmentStore::StoreAndMultisampleResolve, false) ==
         AttachmentStore::DontCare);
  assert(DemoteStoreActionOnOverwrite(AttachmentStore::DontCare, false) == AttachmentStore::DontCare);
  assert(DemoteStoreActionOnOverwrite(AttachmentStore::MultisampleResolve, true) ==
         AttachmentStore::MultisampleResolve);

  // Render -> Render(Clear) dead-store demotion guard.
  assert(CanDemoteRenderStoreToRenderClear(true, true, true, AttachmentLoad::Clear, false));
  assert(!CanDemoteRenderStoreToRenderClear(false, true, true, AttachmentLoad::Clear, false));
  assert(!CanDemoteRenderStoreToRenderClear(true, false, true, AttachmentLoad::Clear, false));
  assert(!CanDemoteRenderStoreToRenderClear(true, true, false, AttachmentLoad::Clear, false));
  assert(!CanDemoteRenderStoreToRenderClear(true, true, true, AttachmentLoad::Load, false));
  assert(!CanDemoteRenderStoreToRenderClear(true, true, true, AttachmentLoad::DontCare, false));
  assert(!CanDemoteRenderStoreToRenderClear(true, true, true, AttachmentLoad::Clear, true)); // readonly DSV

  // Discard -> Render(Load) dead-load demotion guard.
  assert(CanDemoteRenderLoadAfterDiscard(true, AttachmentLoad::Load, false));
  assert(!CanDemoteRenderLoadAfterDiscard(false, AttachmentLoad::Load, false));
  assert(!CanDemoteRenderLoadAfterDiscard(true, AttachmentLoad::Clear, false));
  assert(!CanDemoteRenderLoadAfterDiscard(true, AttachmentLoad::DontCare, false));
  assert(!CanDemoteRenderLoadAfterDiscard(true, AttachmentLoad::Load, true)); // readonly DSV

  std::puts("PASS test_store_action_and_discard_boundaries");
}

void test_residency_delta_optimization() {
  uint64_t enc_id = 0;
  uint32_t mask = 0;

  // Encoder 1: VertexRead -> emits VertexRead.
  uint32_t req = kResVertexRead;
  assert(CheckResidencyDelta(enc_id, mask, 1, req, false));
  assert(req == kResVertexRead && enc_id == 1 && mask == kResVertexRead);

  // Duplicate VertexRead in same encoder -> suppressed.
  req = kResVertexRead;
  assert(!CheckResidencyDelta(enc_id, mask, 1, req, false));

  // Expand to FragmentRead -> emits ONLY FragmentRead delta!
  req = kResFragmentRead;
  assert(CheckResidencyDelta(enc_id, mask, 1, req, false));
  assert(req == kResFragmentRead && mask == (kResVertexRead | kResFragmentRead));

  // ObjectRead then ObjectGsRead -> Metal-equivalent, second MUST be suppressed!
  req = kResObjectRead;
  assert(CheckResidencyDelta(enc_id, mask, 1, req, false));
  assert(req == kResObjectRead);
  req = kResObjectGsRead;
  assert(!CheckResidencyDelta(enc_id, mask, 1, req, false));

  // MeshGsRead then MeshRead -> Metal-equivalent, second MUST be suppressed!
  req = kResMeshGsRead;
  assert(CheckResidencyDelta(enc_id, mask, 1, req, false));
  assert(req == kResMeshRead);
  req = kResMeshRead;
  assert(!CheckResidencyDelta(enc_id, mask, 1, req, false));

  // Upgrade to Write -> emits merged mask containing Write so Metal sees full usage.
  req = kResFragmentWrite;
  assert(CheckResidencyDelta(enc_id, mask, 1, req, false));
  assert((req & kResFragmentWrite) != 0 && (req & kResVertexRead) != 0);

  // Stale encoder id (< current) -> ignored.
  req = kResVertexRead;
  assert(!CheckResidencyDelta(enc_id, mask, 0, req, false));

  // Compute encoder 2: collapses all read bits into canonical read, suppresses repeats.
  req = kResAllRead;
  assert(CheckResidencyDelta(enc_id, mask, 2, req, true));
  assert(req == kResVertexRead);
  req = kResFragmentRead;
  assert(!CheckResidencyDelta(enc_id, mask, 2, req, true));
  req = kResAllWrite;
  assert(CheckResidencyDelta(enc_id, mask, 2, req, true));
  assert(req == (kResVertexRead | kResVertexWrite));
  req = kResAllRead | kResAllWrite;
  assert(!CheckResidencyDelta(enc_id, mask, 2, req, true));

  std::puts("PASS test_residency_delta_optimization");
}

void test_compute_blit_encoder_merging_and_uav_overlap() {
  // Exhaustive 2 x 2 x 2 x 2 = 16 matrix for CanMergeComputeEncoders.
  for (bool en : {false, true}) {
    for (bool fc : {false, true}) {
      for (bool lc : {false, true}) {
        for (bool dep : {false, true}) {
          const bool got = CanMergeComputeEncoders(en, fc, lc, dep);
          const bool expected = en && (fc == lc) && !(fc && dep);
          assert(got == expected);
        }
      }
    }
  }
  assert(CanMergeBlitEncoders(true));
  assert(!CanMergeBlitEncoders(false));

  // Nested BeginUAVOverlap / EndUAVOverlap transitions.
  assert(ShouldSplitComputeForUavOverlap(0, 1, true));   // serial -> concurrent
  assert(!ShouldSplitComputeForUavOverlap(1, 2, true));  // already concurrent
  assert(!ShouldSplitComputeForUavOverlap(2, 1, true));  // still concurrent
  assert(ShouldSplitComputeForUavOverlap(1, 0, true));   // concurrent -> serial
  assert(!ShouldSplitComputeForUavOverlap(0, 0, true));
  assert(!ShouldSplitComputeForUavOverlap(0, 1, false)); // not in compute encoder
  assert(!ShouldSplitComputeForUavOverlap(1, 0, false));

  // Argbuf rebind decision.
  assert(!NeedsComputeArgbufRebind(0x1000, 0));
  assert(!NeedsComputeArgbufRebind(0x1000, 0x1000));
  assert(NeedsComputeArgbufRebind(0x1000, 0x2000));
  assert(NeedsComputeArgbufRebind(0, 0x2000));

  // ClearUAV stay-in-compute guard: only when merge_enabled, serial (depth==0), and not promoting flush.
  assert(ShouldStayInComputeOnClearUav(true, 0, false));
  assert(!ShouldStayInComputeOnClearUav(false, 0, false));
  assert(!ShouldStayInComputeOnClearUav(true, 1, false));
  assert(!ShouldStayInComputeOnClearUav(true, 0, true));

  // Simulate multi-hop Compute encoder command-chain splice (including empty tail and argbuf transitions).
  struct SimCmd {
    uint32_t kind;   // 1 = dispatch, 2 = rebind_argbuf
    uint64_t value;
    SimCmd *next = nullptr;
  };
  struct SimComputeEnc {
    bool concurrent = false;
    uint64_t allocated_argbuf = 0;
    uint64_t tail_argbuf = 0;
    SimCmd cmd_head{};
    SimCmd *cmd_tail = &cmd_head;
  };

  auto splice_compute = [](SimComputeEnc &former, SimComputeEnc &latter, std::vector<SimCmd> &pool) {
    if (NeedsComputeArgbufRebind(former.tail_argbuf, latter.allocated_argbuf)) {
      pool.push_back({2, latter.allocated_argbuf, nullptr});
      former.cmd_tail->next = &pool.back();
      former.cmd_tail = &pool.back();
    }
    if (latter.cmd_head.next != nullptr) {
      former.cmd_tail->next = latter.cmd_head.next;
      former.cmd_tail = latter.cmd_tail;
    }
    if (latter.tail_argbuf != 0)
      former.tail_argbuf = latter.tail_argbuf;
    latter.cmd_head.next = nullptr;
    latter.cmd_tail = &latter.cmd_head;
  };

  std::vector<SimCmd> pool;
  pool.reserve(32);

  // Chain c0(arg=A, disp 1) <- c1(arg=A, empty!) <- c2(arg=B, disp 2) <- c3(arg=B, disp 3).
  SimComputeEnc c0{false, 0xA, 0xA}, c1{false, 0xA, 0xA}, c2{false, 0xB, 0xB}, c3{false, 0xB, 0xB};
  pool.push_back({1, 101, nullptr});
  c0.cmd_tail->next = &pool.back();
  c0.cmd_tail = &pool.back();
  // c1 intentionally empty to guard against empty-tail pointer corruption.
  pool.push_back({1, 202, nullptr});
  c2.cmd_tail->next = &pool.back();
  c2.cmd_tail = &pool.back();
  pool.push_back({1, 303, nullptr});
  c3.cmd_tail->next = &pool.back();
  c3.cmd_tail = &pool.back();

  splice_compute(c0, c1, pool);
  assert(c0.cmd_tail != &c1.cmd_head); // empty splice MUST NOT point tail into dead encoder!
  splice_compute(c0, c2, pool);
  splice_compute(c0, c3, pool);

  // Expected command stream: [disp 101] -> [rebind 0xB] -> [disp 202] -> [disp 303] (no redundant rebind for c3!).
  std::vector<std::pair<uint32_t, uint64_t>> stream;
  for (SimCmd *p = c0.cmd_head.next; p; p = p->next)
    stream.push_back({p->kind, p->value});
  assert(stream.size() == 4);
  assert(stream[0].first == 1 && stream[0].second == 101);
  assert(stream[1].first == 2 && stream[1].second == 0xB);
  assert(stream[2].first == 1 && stream[2].second == 202);
  assert(stream[3].first == 1 && stream[3].second == 303);
  assert(c0.tail_argbuf == 0xB);

  std::puts("PASS test_compute_blit_encoder_merging_and_uav_overlap");
}

void test_hot_path_state_deduplication() {
  // Float4BitsEqual handles exact bits including +0.0f vs -0.0f and identical NaN bit patterns.
  const float a[4] = {0.0f, 0.5f, 1.0f, -1.0f};
  const float b[4] = {0.0f, 0.5f, 1.0f, -1.0f};
  const float neg0[4] = {-0.0f, 0.5f, 1.0f, -1.0f};
  assert(Float4BitsEqual(a, b));
  assert(!Float4BitsEqual(a, neg0));

  // Topology class dedup: disabled or GS/HS present always invalidates.
  assert(!ShouldInvalidateTopologyPipeline(true, 3, 3, false, false));
  assert(ShouldInvalidateTopologyPipeline(true, 3, 2, false, false));
  assert(ShouldInvalidateTopologyPipeline(false, 3, 3, false, false));
  assert(ShouldInvalidateTopologyPipeline(true, 3, 3, true, false));
  assert(ShouldInvalidateTopologyPipeline(true, 3, 3, false, true));

  // DepthStencilState dedup distinguishes full DSS change vs StencilRef-only change vs no-op.
  const int dummy1 = 1, dummy2 = 2;
  bool only_ref = false;
  assert(!ShouldDirtyDepthStencilState(true, &dummy1, &dummy1, 7, 7, only_ref) && !only_ref);
  assert(!ShouldDirtyDepthStencilState(true, &dummy1, &dummy1, 7, 8, only_ref) && only_ref);
  assert(ShouldDirtyDepthStencilState(true, &dummy1, &dummy2, 7, 7, only_ref) && !only_ref);
  assert(ShouldDirtyDepthStencilState(false, &dummy1, &dummy1, 7, 7, only_ref) && !only_ref);

  // BlendFactor dedup.
  assert(!ShouldDirtyBlendFactor(true, a, b));
  assert(ShouldDirtyBlendFactor(true, a, neg0));
  assert(ShouldDirtyBlendFactor(false, a, b));

  // Vertex buffer offset/stride dedup.
  assert(!ShouldEmitVertexBufferOffset(true, 32, 32, 64, 64));
  assert(ShouldEmitVertexBufferOffset(true, 32, 36, 64, 64));
  assert(ShouldEmitVertexBufferOffset(true, 32, 32, 64, 128));
  assert(ShouldEmitVertexBufferOffset(false, 32, 32, 64, 64));

  // Constant buffer range dedup.
  bool off_ch = false;
  assert(!ShouldEmitConstantBufferRange(true, 0, 0, 16, 16, off_ch) && !off_ch);
  assert(ShouldEmitConstantBufferRange(true, 0, 16, 16, 16, off_ch) && off_ch);
  assert(ShouldEmitConstantBufferRange(true, 0, 0, 16, 32, off_ch) && !off_ch);
  assert(ShouldEmitConstantBufferRange(false, 0, 0, 16, 16, off_ch) && off_ch);

  // EncoderStateDedupCache: Render PSO, Compute PSO+TG, DSSO+StencilRef, BlendFactor+StencilRef.
  EncoderStateDedupCache cache;
  assert(cache.ShouldEmitRenderPso(true, 0x111));
  assert(!cache.ShouldEmitRenderPso(true, 0x111));
  assert(cache.ShouldEmitRenderPso(false, 0x111)); // bypass emits
  assert(cache.ShouldEmitRenderPso(true, 0x222));
  cache.InvalidateRenderPso();
  assert(cache.ShouldEmitRenderPso(true, 0x222));

  // DSSO and BlendFactor share stencil_ref coherence!
  const float bf1[4] = {0.25f, 0.5f, 0.75f, 1.0f};
  const float bf2[4] = {0.25f, 0.5f, 0.75f, 0.5f};
  assert(cache.ShouldEmitDepthStencil(true, 0xD1, 5));
  assert(!cache.ShouldEmitDepthStencil(true, 0xD1, 5));
  assert(cache.ShouldEmitBlendFactorAndStencilRef(true, bf1, 5));
  assert(!cache.ShouldEmitBlendFactorAndStencilRef(true, bf1, 5));
  // Updating stencil ref via BlendFactorAndStencilRef MUST invalidate cached DSSO stencil ref too.
  assert(cache.ShouldEmitBlendFactorAndStencilRef(true, bf1, 9));
  assert(cache.ShouldEmitDepthStencil(true, 0xD1, 5));
  // Changing DSSO stencil ref back to 5 MUST make BlendFactorAndStencilRef(bf1, 9) emit again.
  assert(cache.ShouldEmitBlendFactorAndStencilRef(true, bf1, 9));
  assert(cache.ShouldEmitBlendFactorAndStencilRef(true, bf2, 9));
  cache.InvalidateDepthStencil();
  assert(cache.ShouldEmitDepthStencil(true, 0xD1, 9));
  cache.ResetRender();
  assert(cache.ShouldEmitRenderPso(true, 0x222));
  assert(cache.ShouldEmitBlendFactorAndStencilRef(true, bf2, 9));

  // Compute PSO + threadgroup dimensions.
  assert(cache.ShouldEmitComputePso(true, 0xC1, 8, 8, 1));
  assert(!cache.ShouldEmitComputePso(true, 0xC1, 8, 8, 1));
  assert(cache.ShouldEmitComputePso(true, 0xC1, 16, 8, 1)); // TG changed -> must emit
  assert(cache.ShouldEmitComputePso(true, 0xC2, 16, 8, 1));
  cache.InvalidateComputePso();
  assert(cache.ShouldEmitComputePso(true, 0xC2, 16, 8, 1));
  cache.ResetCompute();
  assert(cache.ShouldEmitComputePso(true, 0xC2, 16, 8, 1));

  std::puts("PASS test_hot_path_state_deduplication");
}

void test_dynamic_trim_sync_and_direct_paths() {
  // Exhaustive equivalence check: O(dropped) ComputeDynamicTrimCount vs full O(N) reference scan.
  auto ref_trim = [](const std::vector<uint64_t> &fifo, size_t keep, uint64_t coherent) -> size_t {
    size_t eligible = 0;
    for (uint64_t w : fifo) {
      if (w <= coherent)
        ++eligible;
    }
    return eligible > keep ? (eligible - keep) : 0;
  };

  for (size_t keep : {size_t(0), size_t(1), size_t(4), size_t(64)}) {
    for (size_t eligible = 0; eligible <= 80; eligible += (eligible < 10 ? 1 : 7)) {
      for (size_t inflight : {size_t(0), size_t(1), size_t(5), size_t(20)}) {
        std::vector<uint64_t> fifo;
        fifo.reserve(eligible + inflight);
        for (size_t i = 0; i < eligible; ++i)
          fifo.push_back(10 + (i / 2)); // non-decreasing <= 100
        for (size_t i = 0; i < inflight; ++i)
          fifo.push_back(101 + i);      // strictly > 100
        const uint64_t coherent = 100;
        const size_t got = ComputeDynamicTrimCount(
            fifo.size(), keep, [&](size_t idx) { return fifo[idx]; }, coherent
        );
        const size_t expected = ref_trim(fifo, keep, coherent);
        assert(got == expected);
        // Hard invariant: never trim an in-flight entry (> coherent).
        for (size_t i = 0; i < got; ++i)
          assert(fifo[i] <= coherent);
        // Hard invariant: remaining eligible count is min(eligible, keep).
        size_t rem_eligible = 0;
        for (size_t i = got; i < fifo.size(); ++i) {
          if (fifo[i] <= coherent)
            ++rem_eligible;
        }
        assert(rem_eligible == (eligible < keep ? eligible : keep));
      }
    }
  }

  // EventQuery / Timestamp flush guard.
  assert(!ShouldFlushForPendingEventQuery(10, 10, true));  // D3D11_ASYNC_GETDATA_DONOTFLUSH
  assert(ShouldFlushForPendingEventQuery(10, 10, false));  // query in current uncommitted chunk -> must flush
  assert(ShouldFlushForPendingEventQuery(10, 11, false));  // future/edge -> flush
  assert(!ShouldFlushForPendingEventQuery(11, 10, false)); // query already committed in chunk 10 -> skip flush!
  assert(ShouldFlushForPendingEventQuery(50, 0, false));   // unknown issue chunk -> conservative flush

  // Direct shared buffer update & staging copy guards (strictly off on macOS / Remote Metal / opt=0).
  assert(CanDirectSharedBufferUpdate(true, false, true, true, true));
  assert(!CanDirectSharedBufferUpdate(false, false, true, true, true)); // macOS Managed needs didModifyRange
  assert(!CanDirectSharedBufferUpdate(true, true, true, true, true));   // Remote Metal needs IPC
  assert(!CanDirectSharedBufferUpdate(true, false, false, true, true)); // opt switch off
  assert(!CanDirectSharedBufferUpdate(true, false, true, false, true)); // no mapped memory
  assert(CanDirectSharedBufferUpdate(false, true, false, true, false)); // non-GpuManaged always direct

  assert(CanDirectSharedStagingCopy(true, false, true, true));
  assert(!CanDirectSharedStagingCopy(false, false, true, true));
  assert(!CanDirectSharedStagingCopy(true, true, true, true));
  assert(!CanDirectSharedStagingCopy(true, false, false, true));
  assert(!CanDirectSharedStagingCopy(true, false, true, false));

  // Two-phase spin-then-yield threshold.
  assert(!ShouldYieldSpinLock(0));
  assert(!ShouldYieldSpinLock(kDeviceMutexSpinBeforeYield - 1));
  assert(ShouldYieldSpinLock(kDeviceMutexSpinBeforeYield));
  assert(ShouldYieldSpinLock(kDeviceMutexSpinBeforeYield + 100));

  std::puts("PASS test_dynamic_trim_sync_and_direct_paths");
}

void test_typeless_and_keep_shader_ir_defaults() {
  assert(DefaultTypelessCompressionEnabled());
  assert(!DefaultKeepShaderIR());

  // Color typeless drops PFV by default when compression=true and always_pfv=false.
  assert(ShouldDropTypelessPfv(true, false, false, false));
  // DXMT_TYPELESS_COMPRESSION=0 restores PFV.
  assert(!ShouldDropTypelessPfv(false, false, false, false));
  // DXMT_TYPELESS_PFV=1 restores PFV even when compression=true.
  assert(!ShouldDropTypelessPfv(true, true, false, false));
  // Depth/stencil planar & BC formats MUST keep PFV regardless.
  assert(!ShouldDropTypelessPfv(true, false, true, false));
  assert(!ShouldDropTypelessPfv(true, false, false, true));
  assert(!ShouldDropTypelessPfv(true, false, true, true));

  std::puts("PASS test_typeless_and_keep_shader_ir_defaults");
}

void test_memory_pressure_budgets_and_trim() {
  // Tier clamping.
  assert(ClampMemoryPressureTier(0) == MemoryPressureTier::Normal);
  assert(ClampMemoryPressureTier(1) == MemoryPressureTier::Warn);
  assert(ClampMemoryPressureTier(2) == MemoryPressureTier::Critical);
  assert(ClampMemoryPressureTier(3) == MemoryPressureTier::Terminal);
  assert(ClampMemoryPressureTier(99) == MemoryPressureTier::Terminal);

  // Rate-limited poll guard.
  assert(!ShouldPollMemoryPressure(1, 0));
  assert(!ShouldPollMemoryPressure(1, 60));
  assert(!ShouldPollMemoryPressure(59, 60));
  assert(ShouldPollMemoryPressure(60, 60));
  assert(ShouldPollMemoryPressure(120, 60));

  // Staging rename budget tiering.
  assert(EffectiveStagingRenameBudgetMB(false, RingMemoryTier::High, -1) == 256);
  assert(EffectiveStagingRenameBudgetMB(false, RingMemoryTier::Low, -1) == 256);
  assert(EffectiveStagingRenameBudgetMB(true, RingMemoryTier::High, -1) == 128);
  assert(EffectiveStagingRenameBudgetMB(true, RingMemoryTier::Medium, -1) == 64);
  assert(EffectiveStagingRenameBudgetMB(true, RingMemoryTier::Low, -1) == 64);
  assert(EffectiveStagingRenameBudgetMB(true, RingMemoryTier::Low, 0) == 0);
  assert(EffectiveStagingRenameBudgetMB(true, RingMemoryTier::High, 320) == 320);

  // RefillWorker budget tiering.
  assert(EffectiveRefillBudgetBytes(false, MemoryPressureTier::Normal, -1) == (size_t(192) << 20));
  assert(EffectiveRefillBudgetBytes(false, MemoryPressureTier::Critical, -1) == (size_t(192) << 20));
  assert(EffectiveRefillBudgetBytes(true, MemoryPressureTier::Normal, -1) == (size_t(64) << 20));
  assert(EffectiveRefillBudgetBytes(true, MemoryPressureTier::Warn, -1) == (size_t(64) << 20));
  assert(EffectiveRefillBudgetBytes(true, MemoryPressureTier::Critical, -1) == (size_t(32) << 20));
  assert(EffectiveRefillBudgetBytes(true, MemoryPressureTier::Terminal, -1) == (size_t(32) << 20));
  assert(EffectiveRefillBudgetBytes(true, MemoryPressureTier::Critical, 16) == (size_t(16) << 20));
  assert(EffectiveRefillBudgetBytes(true, MemoryPressureTier::Normal, 0) == 0);

  // DynamicLinearTexture & DynamicBuffer high-water caps.
  assert(DynamicLinearTexHighWater(MemoryPressureTier::Normal) == 8);
  assert(DynamicLinearTexHighWater(MemoryPressureTier::Warn) == 2);
  assert(DynamicLinearTexHighWater(MemoryPressureTier::Critical) == 0);
  assert(DynamicLinearTexHighWater(MemoryPressureTier::Terminal) == 0);
  assert(DynamicBufferTrimKeepForPressure(MemoryPressureTier::Normal) == 64);
  assert(DynamicBufferTrimKeepForPressure(MemoryPressureTier::Warn) == 8);
  assert(DynamicBufferTrimKeepForPressure(MemoryPressureTier::Critical) == 0);

  // Ring trim safety invariant: NEVER evict blocks > coherent_id, no trim on Normal.
  assert(!ShouldEvictRingBlockOnTrim(5, 10, MemoryPressureTier::Normal));
  assert(ShouldEvictRingBlockOnTrim(5, 10, MemoryPressureTier::Warn));
  assert(ShouldEvictRingBlockOnTrim(10, 10, MemoryPressureTier::Warn));
  assert(!ShouldEvictRingBlockOnTrim(11, 10, MemoryPressureTier::Warn));
  assert(!ShouldEvictRingBlockOnTrim(11, 10, MemoryPressureTier::Critical));
  assert(!ShouldEvictRingBlockOnTrim(11, 10, MemoryPressureTier::Terminal));
  assert(ShouldEvictRingBlockOnTrim(10, 10, MemoryPressureTier::Critical));

  // Staging shrink invariant: never evict in-flight; Warn shrinks only above budget; Critical shrinks all idle.
  assert(!ShouldShrinkStagingEntry(11, 10, 200u << 20, 64u << 20, MemoryPressureTier::Critical));
  assert(!ShouldShrinkStagingEntry(5, 10, 200u << 20, 64u << 20, MemoryPressureTier::Normal));
  assert(!ShouldShrinkStagingEntry(5, 10, 32u << 20, 64u << 20, MemoryPressureTier::Warn));
  assert(ShouldShrinkStagingEntry(5, 10, 65u << 20, 64u << 20, MemoryPressureTier::Warn));
  assert(ShouldShrinkStagingEntry(5, 10, 1u << 20, 0, MemoryPressureTier::Warn));
  assert(ShouldShrinkStagingEntry(5, 10, 1u << 20, 64u << 20, MemoryPressureTier::Critical));

  // Simulate DynamicLinearTexture trim under Normal -> Warn -> Critical with in-flight tail.
  std::vector<uint64_t> ltex_fifo = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}; // 10..12 in flight (> 9)
  const uint64_t coherent = 9;
  size_t drop_norm = ComputeDynamicTrimCount(
      ltex_fifo.size(), DynamicLinearTexHighWater(MemoryPressureTier::Normal),
      [&](size_t i) { return ltex_fifo[i]; }, coherent
  );
  assert(drop_norm == 1); // 9 eligible, keep 8 -> drop 1
  size_t drop_warn = ComputeDynamicTrimCount(
      ltex_fifo.size(), DynamicLinearTexHighWater(MemoryPressureTier::Warn),
      [&](size_t i) { return ltex_fifo[i]; }, coherent
  );
  assert(drop_warn == 7); // 9 eligible, keep 2 -> drop 7
  size_t drop_crit = ComputeDynamicTrimCount(
      ltex_fifo.size(), DynamicLinearTexHighWater(MemoryPressureTier::Critical),
      [&](size_t i) { return ltex_fifo[i]; }, coherent
  );
  assert(drop_crit == 9); // 9 eligible, keep 0 -> drop 9, leave 3 in-flight intact!

  std::puts("PASS test_memory_pressure_budgets_and_trim");
}

void test_vector_clear_and_resolve_policy() {
  // Vectorized clear_buffer_uint dispatch count across all tail boundaries.
  assert(ClearBufferVectorDispatchCount(0) == 0);
  assert(ClearBufferVectorDispatchCount(1) == 1);
  assert(ClearBufferVectorDispatchCount(2) == 1);
  assert(ClearBufferVectorDispatchCount(3) == 1);
  assert(ClearBufferVectorDispatchCount(4) == 1);
  assert(ClearBufferVectorDispatchCount(5) == 2);
  assert(ClearBufferVectorDispatchCount(7) == 2);
  assert(ClearBufferVectorDispatchCount(8) == 2);
  assert(ClearBufferVectorDispatchCount(9) == 3);
  assert(ClearBufferVectorDispatchCount(15) == 4);
  assert(ClearBufferVectorDispatchCount(16) == 4);
  assert(ClearBufferVectorDispatchCount(17) == 5);
  assert(ClearBufferVectorDispatchCount(0xffffffffull) == 0x40000000ull);
  assert(ClearBufferVectorDispatchCount(0x100000000ull) == 0x40000000ull);

  // Alignment & tail guard for uint4 store.
  assert(CanUseVectorUint4Store(0x1000, 0, 4));
  assert(CanUseVectorUint4Store(0x1010, 4, 8));
  assert(!CanUseVectorUint4Store(0x1004, 0, 4)); // unaligned 4B
  assert(!CanUseVectorUint4Store(0x1008, 0, 4)); // unaligned 8B
  assert(!CanUseVectorUint4Store(0x100c, 0, 4)); // unaligned 12B
  assert(!CanUseVectorUint4Store(0x1000, 0, 3)); // tail < 4
  assert(!CanUseVectorUint4Store(0x1000, 4, 7)); // tail < 4

  // Exhaustive CPU model matching dxmt_command.metal clear_buffer_uint logic.
  for (size_t base_off : {size_t(0), size_t(1), size_t(2), size_t(3)}) {
    for (uint32_t size : {0u, 1u, 2u, 3u, 4u, 5u, 7u, 8u, 9u, 15u, 16u, 17u, 63u, 64u, 65u, 1023u}) {
      constexpr uint32_t kSentinel = 0xdeadbeefu;
      constexpr uint32_t kFill = 0x12345678u;
      alignas(16) std::vector<uint32_t> buf(base_off + size + 8u, kSentinel);
      uint32_t *tex = buf.data() + base_off;
      const uint64_t grid = ClearBufferVectorDispatchCount(size);
      const uint32_t q = size >> 2;
      for (uint32_t pos = 0; pos < grid; ++pos) {
        if (pos < q) {
          uint32_t *dst = tex + (size_t(pos) << 2);
          if (CanUseVectorUint4Store(reinterpret_cast<uintptr_t>(dst), pos << 2, size)) {
            dst[0] = kFill;
            dst[1] = kFill;
            dst[2] = kFill;
            dst[3] = kFill;
          } else {
            dst[0] = kFill;
            dst[1] = kFill;
            dst[2] = kFill;
            dst[3] = kFill;
          }
        } else if (pos == q) {
          for (uint32_t i = q << 2; i < size; ++i)
            tex[i] = kFill;
        }
      }
      for (size_t i = 0; i < base_off; ++i)
        assert(buf[i] == kSentinel);
      for (size_t i = 0; i < size; ++i)
        assert(tex[i] == kFill);
      for (size_t i = base_off + size; i < buf.size(); ++i)
        assert(buf[i] == kSentinel);
    }
  }

  // ResolvePass store action matrix.
  // Memoryless MUST always use MultisampleResolve (cannot store).
  assert(ResolveStoreAction(false, true, false) == AttachmentStore::MultisampleResolve);
  assert(ResolveStoreAction(true, true, false) == AttachmentStore::MultisampleResolve);
  assert(ResolveStoreAction(false, true, true) == AttachmentStore::MultisampleResolve);
  assert(ResolveStoreAction(true, true, true) == AttachmentStore::MultisampleResolve);
  // Private MSAA source: drop store ONLY when opt_enabled && dead_after.
  assert(ResolveStoreAction(true, false, true) == AttachmentStore::MultisampleResolve);
  assert(ResolveStoreAction(false, false, true) == AttachmentStore::StoreAndMultisampleResolve);
  assert(ResolveStoreAction(true, false, false) == AttachmentStore::StoreAndMultisampleResolve);
  assert(ResolveStoreAction(false, false, false) == AttachmentStore::StoreAndMultisampleResolve);

  std::puts("PASS test_vector_clear_and_resolve_policy");
}

void test_wave7_cs_clear_plan_resolve_fuse_and_bc_strips() {
  // 1. cs_clear_buffer_uint alignment plan: 18 offsets x 25 sizes = 450 cases + size=0 + non-4B addr.
  constexpr uint32_t kSentinel = 0xDEADC0DEu;
  constexpr uint32_t kFill = 0x13579BDFu;
  constexpr uint32_t kSizes[] = {
      0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 129, 255, 256, 1025,
  };
  {
    auto p0 = ComputeClearBufferUintPlan(0x1000, 0);
    assert(p0.dispatch_count == 0 && p0.vec4_count == 0 && p0.lead_elems == 0 && p0.tail_start == 0);
    auto p_bad = ComputeClearBufferUintPlan(0x1002, 10);
    assert(!p_bad.aligned_fast_path && p_bad.dispatch_count == 3);
  }
  size_t cases = 0;
  for (uint32_t off = 0; off < 18; ++off) {
    for (uint32_t size : kSizes) {
      std::vector<uint32_t> buf(off + size + 16, kSentinel);
      uint32_t *base = buf.data() + off;
      auto plan = ComputeClearBufferUintPlan(reinterpret_cast<uintptr_t>(base), size);
      if (size == 0) {
        assert(plan.dispatch_count == 0);
      } else {
        assert(plan.aligned_fast_path);
        assert(plan.lead_elems <= 3 && plan.lead_elems <= size);
        assert(plan.tail_start == plan.lead_elems + (plan.vec4_count << 2));
        assert(plan.tail_start <= size && (size - plan.tail_start) <= 3);
        assert(plan.dispatch_count == ClearBufferVectorDispatchCount(size));
        for (uint32_t pos = 0; pos < plan.dispatch_count; ++pos) {
          if (pos == 0) {
            for (uint32_t i = 0; i < plan.lead_elems; ++i)
              base[i] = kFill;
          }
          if (pos < plan.vec4_count) {
            uint32_t *dst = base + plan.lead_elems + (static_cast<size_t>(pos) << 2);
            assert((reinterpret_cast<uintptr_t>(dst) & 15u) == 0u);
            dst[0] = dst[1] = dst[2] = dst[3] = kFill;
          } else if (pos == plan.vec4_count) {
            for (uint32_t i = plan.tail_start; i < size; ++i)
              base[i] = kFill;
          }
        }
      }
      for (size_t i = 0; i < off; ++i)
        assert(buf[i] == kSentinel);
      for (size_t i = 0; i < size; ++i)
        assert(base[i] == kFill);
      for (size_t i = off + size; i < buf.size(); ++i)
        assert(buf[i] == kSentinel);
      ++cases;
    }
  }
  assert(cases == 450);

  // 2. RenderPass -> ResolvePass fusion admission matrix.
  ResolveFuseCandidate ok{};
  ok.fuse_enabled = true;
  ok.has_custom_pso = false;
  ok.is_depth = false;
  ok.same_allocation = true;
  ok.color_has_resolve = false;
  ok.color_store_is_store = true;
  ok.view_matched = true;
  ok.src_is_multisampled = true;
  ok.dst_is_single_sample = true;
  ok.dst_aliases_render_attachment = false;
  ok.has_subrect = false;
  ok.has_dst_origin = false;
  ok.full_size_match = true;
  assert(CanFuseRenderResolve(ok));

  auto reject = [&](auto mutate) {
    ResolveFuseCandidate c = ok;
    mutate(c);
    assert(!CanFuseRenderResolve(c));
  };
  reject([](auto &c) { c.fuse_enabled = false; });
  reject([](auto &c) { c.has_custom_pso = true; });
  reject([](auto &c) { c.is_depth = true; });
  reject([](auto &c) { c.same_allocation = false; });
  reject([](auto &c) { c.color_has_resolve = true; });
  reject([](auto &c) { c.color_store_is_store = false; });
  reject([](auto &c) { c.view_matched = false; });
  reject([](auto &c) { c.src_is_multisampled = false; });
  reject([](auto &c) { c.dst_is_single_sample = false; });
  reject([](auto &c) { c.dst_aliases_render_attachment = true; });
  reject([](auto &c) { c.has_subrect = true; });
  reject([](auto &c) { c.has_dst_origin = true; });
  reject([](auto &c) { c.full_size_match = false; });

  // 3. Direct/strip BC software decode dimension and overflow checks.
  size_t pitch = 0, slice = 0;
  uint32_t strip_rows = 0;
  // Normal 1024x1024 RGBA8 (4 B/texel) -> pitch 4096, slice 4 MiB, strip <= 2 MiB and multiple of 4.
  assert(ComputeBCStripDimensions(1024, 1024, 4, 2u << 20, pitch, slice, strip_rows));
  assert(pitch == 4096 && slice == (4u << 20));
  assert(strip_rows >= 4 && (strip_rows & 3u) == 0 && size_t(strip_rows) * pitch <= (2u << 20));
  // Large 8160x8160 RGBA8 (~254 MiB decoded) -> strip bounded strictly to <= 2 MiB.
  assert(ComputeBCStripDimensions(8160, 8160, 4, 2u << 20, pitch, slice, strip_rows));
  assert(pitch == 32640 && slice == 8160ull * 32640ull);
  assert(strip_rows >= 4 && (strip_rows & 3u) == 0 && size_t(strip_rows) * pitch <= (2u << 20));
  // Non-multiple-of-4 small texture (13x10 BC4u 1 B/texel).
  assert(ComputeBCStripDimensions(13, 10, 1, 2u << 20, pitch, slice, strip_rows));
  assert(pitch == 13 && slice == 130 && strip_rows == 12);
  // Overflow & zero rejections.
  assert(!ComputeBCStripDimensions(0, 64, 4, 2u << 20, pitch, slice, strip_rows));
  assert(!ComputeBCStripDimensions(64, 0, 4, 2u << 20, pitch, slice, strip_rows));
  assert(!ComputeBCStripDimensions(64, 64, 0, 2u << 20, pitch, slice, strip_rows));
  assert(!ComputeBCStripDimensions(65536, 65536, 4, 2u << 20, pitch, slice, strip_rows));
  // ShouldUseDirectBCDecode guards.
  assert(ShouldUseDirectBCDecode(true, true, false, 1, 1024, 1024, 4, pitch, slice));
  assert(pitch == 4096 && slice == (4u << 20));
  assert(!ShouldUseDirectBCDecode(false, true, false, 1, 1024, 1024, 4, pitch, slice));
  assert(!ShouldUseDirectBCDecode(true, false, false, 1, 1024, 1024, 4, pitch, slice));
  assert(!ShouldUseDirectBCDecode(true, true, true, 1, 1024, 1024, 4, pitch, slice));
  assert(!ShouldUseDirectBCDecode(true, true, false, 2, 1024, 1024, 4, pitch, slice));

  std::puts("PASS test_wave7_cs_clear_plan_resolve_fuse_and_bc_strips");
}

void
test_wave8_renamable_trim_marshal_pressure_and_presenter() {
  // 1. RenamableTexturePool trim policy & hard GPU in-flight safety invariants.
  assert(RenamableTexturePoolKeepIdle(MemoryPressureTier::Normal) == static_cast<size_t>(-1));
  assert(RenamableTexturePoolKeepIdle(MemoryPressureTier::Warn) == 2);
  assert(RenamableTexturePoolKeepIdle(MemoryPressureTier::Critical) == 0);
  assert(RenamableTexturePoolKeepIdle(MemoryPressureTier::Terminal) == 0);

  // Never evict under Normal pressure.
  assert(!ShouldEvictRenamableSlot(10, 10, 100, false, MemoryPressureTier::Normal));
  // Never evict active slot even under Terminal pressure.
  assert(!ShouldEvictRenamableSlot(1, 1, 100, true, MemoryPressureTier::Terminal));
  // Never evict if pool last_used_seq > coherent_id.
  assert(!ShouldEvictRenamableSlot(101, 10, 100, false, MemoryPressureTier::Critical));
  // Never evict if Allocation::lastRetainedSeqId > coherent_id (still referenced in flight!).
  assert(!ShouldEvictRenamableSlot(10, 101, 100, false, MemoryPressureTier::Critical));
  // Safe idle slot at boundary (== coherent_id) is evictable on Warn/Critical/Terminal.
  assert(ShouldEvictRenamableSlot(100, 100, 100, false, MemoryPressureTier::Warn));
  assert(ShouldEvictRenamableSlot(50, 99, 100, false, MemoryPressureTier::Critical));
  assert(ShouldEvictRenamableSlot(0, 0, 0, false, MemoryPressureTier::Terminal));

  // 2. Effective pressure tier = max(arch_tier, ext_tier), clamped to 0..3.
  assert(ComputeEffectivePressureTier(0, 0) == 0);
  assert(ComputeEffectivePressureTier(1, 0) == 1);
  assert(ComputeEffectivePressureTier(0, 2) == 2);
  assert(ComputeEffectivePressureTier(2, 1) == 2);
  assert(ComputeEffectivePressureTier(3, 1) == 3);
  assert(ComputeEffectivePressureTier(99, 0) == 3);
  assert(ComputeEffectivePressureTier(0, 42) == 3);

  // 3. TS/GS draw arguments marshal underflow, div-by-zero, and 64-bit overflow guards.
  {
    auto d = ComputeTSMarshalDispatch(0, 4, 3, 8, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    d = ComputeTSMarshalDispatch(12, 0, 3, 8, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    d = ComputeTSMarshalDispatch(12, 2, 0, 8, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    d = ComputeTSMarshalDispatch(12, 2, 3, 0, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    // count < control_point_count -> patch_count_per_instance == 0 (no underflow!).
    d = ComputeTSMarshalDispatch(2, 4, 3, 8, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    // Valid: 25 verts / 3 cp = 8 patches; ceil(8 / 8) = 1 tg * 3 instances.
    d = ComputeTSMarshalDispatch(25, 3, 3, 8, 1024);
    assert(d.x == 1 && d.y == 3 && d.z == 1);
    // Valid: 27 verts / 3 cp = 9 patches; ceil(9 / 8) = 2 tg * 3 instances = 6.
    d = ComputeTSMarshalDispatch(27, 3, 3, 8, 6);
    assert(d.x == 2 && d.y == 3 && d.z == 1);
    // Exceeds max_object_threadgroups.
    d = ComputeTSMarshalDispatch(27, 3, 3, 8, 5);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    // 64-bit multiplication overflow guard (UINT32_MAX * UINT32_MAX must NOT wrap to <= max_tg!).
    d = ComputeTSMarshalDispatch(0xFFFFFFFFu, 0xFFFFFFFFu, 1, 1, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
  }
  {
    auto d = ComputeGSMarshalDispatch(0, 2, 32, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    d = ComputeGSMarshalDispatch(32, 0, 32, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    d = ComputeGSMarshalDispatch(32, 2, 0, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    d = ComputeGSMarshalDispatch(33, 4, 32, 8);
    assert(d.x == 2 && d.y == 4 && d.z == 1);
    d = ComputeGSMarshalDispatch(33, 4, 32, 7);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    // Would wrap in 32-bit uint: x = 0x10000, instances = 0x10000 -> x * instances == 0 in uint32!
    d = ComputeGSMarshalDispatch(0x10000u, 0x10000u, 1, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
    d = ComputeGSMarshalDispatch(0xFFFFFFFFu, 0xFFFFFFFFu, 1, 1024);
    assert(d.x == 0 && d.y == 0 && d.z == 0);
  }

  // 4. Presenter sRGB hardware ROP contract (never double-sRGB, never skip needed sRGB).
  {
    bool shader_srgb = false;
    // Default off.
    assert(!ResolvePresenterSrgbMode(false, false, false, true, true, shader_srgb) && shader_srgb);
    assert(!ResolvePresenterSrgbMode(false, false, false, false, false, shader_srgb) && !shader_srgb);
    // Enabled, SDR, no gamma, sRGB source & sRGB layer -> HW ROP encodes, shader skips pow().
    assert(ResolvePresenterSrgbMode(true, false, false, true, true, shader_srgb) && !shader_srgb);
    // Enabled, layer fell back to non-sRGB -> shader keeps to_srgb().
    assert(!ResolvePresenterSrgbMode(true, false, false, true, false, shader_srgb) && shader_srgb);
    // Enabled, HDR -> must not use sRGB layer.
    assert(!ResolvePresenterSrgbMode(true, true, false, true, true, shader_srgb) && shader_srgb);
    // Enabled, gamma ramp active -> must not use sRGB layer.
    assert(!ResolvePresenterSrgbMode(true, false, true, true, true, shader_srgb) && shader_srgb);
    // Linear source -> neither HW nor shader sRGB.
    assert(!ResolvePresenterSrgbMode(true, false, false, false, true, shader_srgb) && !shader_srgb);
  }

  std::puts("PASS test_wave8_renamable_trim_marshal_pressure_and_presenter");
}

} // namespace

int main() {
  test_gpu_timestamps();
  test_ring_adaptive_policy();
  test_memoryless_safety_matrix();
  test_store_action_and_discard_boundaries();
  test_residency_delta_optimization();
  test_compute_blit_encoder_merging_and_uav_overlap();
  test_hot_path_state_deduplication();
  test_dynamic_trim_sync_and_direct_paths();
  test_typeless_and_keep_shader_ir_defaults();
  test_memory_pressure_budgets_and_trim();
  test_vector_clear_and_resolve_policy();
  test_wave7_cs_clear_plan_resolve_fuse_and_bc_strips();
  test_wave8_renamable_trim_marshal_pressure_and_presenter();
  std::puts("All DeckDXMTOptTest checks passed.");
  return 0;
}
