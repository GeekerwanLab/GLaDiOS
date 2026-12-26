// Host C++20 regression tests for Wave 10 DXMT hardening (OptDXMTWave10.patch).
// Covers:
// 1. FinishCommandList safe draining of multiple active visibility queries (DXMT-1)
// 2. MemorylessFallbackZeroInit render_target_array_length rules (D2-P1-1)
// 3. Render -> Resolve fusion boundaries: array length, non-zero subresource, format match (D2-P1-2)
// 4. RenamableTexturePool::getNext(0) initial slot protection & seq_id semantics (D2-P1-4)
// 5. Resolve -> Clear exact attachment matching (D2-P2-2)
// 6. Raw buffer clear suballocation byte-offset -> uint element index (offset >> 2) (D2-P2-3)
// 7. Clear threadgroup fallback {8, 4, 1} when max threads < 256 / unsupported family (D2-P2-4)
//
// Build & run:
//   clang++ -std=c++20 -O2 -Wall -Wextra -Werror -fsanitize=address,undefined \
//     Tests/Graphics/DeckDXMTWave10Test.cpp -o /tmp/DeckDXMTWave10Test && /tmp/DeckDXMTWave10Test

#include "../../Runtime/Graphics/DeckDXMTOptPolicy.hpp"

#include <algorithm>
#include <array>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <unordered_map>
#include <utility>
#include <vector>

namespace {

using dxmt::opt::CanFuseRenderResolve;
using dxmt::opt::MemoryPressureTier;
using dxmt::opt::RenamableTexturePoolKeepIdle;
using dxmt::opt::ResolveFuseCandidate;
using dxmt::opt::ShouldEvictRenamableSlot;

int g_failures = 0;

void
Check(bool cond, const char *msg, int line) {
  if (!cond) {
    std::fprintf(stderr, "FAIL line %d: %s\n", line, msg);
    ++g_failures;
  }
}

#define CHECK(expr) Check((expr), #expr, __LINE__)

// ============================================================================
// 1. DXMT-1: Safe draining of building_visibility_queries during FinishCommandList
// ============================================================================

struct FakeQuery {
  void *key;
  uint32_t id;
  bool should_erase_in_end = true;
  bool ended = false;
};

struct FakeDeferredContext {
  std::unordered_map<void *, std::pair<FakeQuery *, uint32_t>> building_visibility_queries;
  std::vector<uint32_t> ended_ids;
  size_t end_calls = 0;

  void End(FakeQuery *q) {
    ++end_calls;
    auto it = building_visibility_queries.find(q->key);
    if (it == building_visibility_queries.end())
      return;
    q->ended = true;
    ended_ids.push_back(it->second.second);
    if (q->should_erase_in_end) {
      building_visibility_queries.erase(it);
    }
  }

  // Mirrors the exact loop in OptDXMTWave10.patch d3d11_context_def.cpp
  void FinishDrain() {
    while (!building_visibility_queries.empty()) {
      auto it = building_visibility_queries.begin();
      void *key = it->first;
      auto *query = it->second.first;
      const size_t prev_size = building_visibility_queries.size();
      if (query) {
        End(query);
      }
      if (building_visibility_queries.size() >= prev_size) {
        building_visibility_queries.erase(key);
      }
    }
    building_visibility_queries.clear();
  }
};

void
TestFinishCommandListDrain() {
  // Empty map
  {
    FakeDeferredContext ctx;
    ctx.FinishDrain();
    CHECK(ctx.building_visibility_queries.empty());
    CHECK(ctx.end_calls == 0);
  }

  // Many active queries (forces bucket layout variety, triggers ASan/UBSan if iterator misused)
  {
    FakeDeferredContext ctx;
    std::vector<std::unique_ptr<FakeQuery>> queries;
    constexpr size_t kCount = 64;
    for (size_t i = 0; i < kCount; ++i) {
      auto q = std::make_unique<FakeQuery>();
      q->key = q.get();
      q->id = static_cast<uint32_t>(i);
      ctx.building_visibility_queries.insert({q->key, {q.get(), q->id}});
      queries.push_back(std::move(q));
    }
    ctx.FinishDrain();
    CHECK(ctx.building_visibility_queries.empty());
    CHECK(ctx.end_calls == kCount);
    CHECK(ctx.ended_ids.size() == kCount);
    for (const auto &q : queries) {
      CHECK(q->ended);
    }
  }

  // Guard rail: End() fails to erase (or nullptr query) must not infinite-loop
  {
    FakeDeferredContext ctx;
    FakeQuery stuck{};
    stuck.key = &stuck;
    stuck.id = 7;
    stuck.should_erase_in_end = false;

    FakeQuery normal{};
    normal.key = &normal;
    normal.id = 8;
    normal.should_erase_in_end = true;

    int null_tag = 0;
    ctx.building_visibility_queries.insert({stuck.key, {&stuck, stuck.id}});
    ctx.building_visibility_queries.insert({normal.key, {&normal, normal.id}});
    ctx.building_visibility_queries.insert({&null_tag, {nullptr, 9}});

    ctx.FinishDrain();
    CHECK(ctx.building_visibility_queries.empty());
    CHECK(normal.ended);
    CHECK(stuck.ended);
    CHECK(ctx.end_calls == 2);
  }

  // Guard rail: key mismatch (simulated multiple-inheritance offset) where find(q) misses
  {
    FakeDeferredContext ctx;
    int fake_key = 0;
    FakeQuery mismatched{};
    mismatched.key = &mismatched; // differs from map key &fake_key
    mismatched.id = 42;
    ctx.building_visibility_queries.insert({&fake_key, {&mismatched, 42}});
    ctx.FinishDrain();
    CHECK(ctx.building_visibility_queries.empty());
    CHECK(ctx.end_calls == 1);
    CHECK(!mismatched.ended);
  }
}

// ============================================================================
// 2. D2-P1-1: MemorylessFallbackZeroInit render_target_array_length
// ============================================================================

enum class TexType : uint32_t {
  Tex1D = 0,
  Tex1DArray = 1,
  Tex2D = 2,
  Tex2DArray = 3,
  Tex2DMS = 4,
  TexCube = 5,
  TexCubeArray = 6,
  Tex3D = 7,
  Tex2DMSArray = 8,
};

uint32_t
ComputeZeroInitArrayLength(TexType type, uint32_t array_len, uint32_t full_view_array_len, uint32_t depth) {
  const bool is_layered = (type == TexType::Tex2DArray || type == TexType::Tex2DMSArray ||
                           type == TexType::TexCube || type == TexType::TexCubeArray ||
                           type == TexType::Tex3D);
  if (!is_layered)
    return 0;
  if (type == TexType::Tex3D)
    return depth;
  if (type == TexType::TexCube || type == TexType::TexCubeArray)
    return full_view_array_len;
  return array_len;
}

void
TestMemorylessFallbackZeroInitArrayLength() {
  // Non-layered 2D and 2DMultisample MUST pass 0 (MTL_DEBUG_LAYER violation if 1)
  CHECK(ComputeZeroInitArrayLength(TexType::Tex2D, 1, 1, 1) == 0);
  CHECK(ComputeZeroInitArrayLength(TexType::Tex2DMS, 1, 1, 1) == 0);
  CHECK(ComputeZeroInitArrayLength(TexType::Tex1D, 1, 1, 1) == 0);

  // Layered types preserve exact Metal renderTargetArrayLength
  CHECK(ComputeZeroInitArrayLength(TexType::Tex2DArray, 4, 4, 1) == 4);
  CHECK(ComputeZeroInitArrayLength(TexType::Tex2DMSArray, 2, 2, 1) == 2);
  CHECK(ComputeZeroInitArrayLength(TexType::TexCube, 1, 6, 1) == 6);
  CHECK(ComputeZeroInitArrayLength(TexType::TexCubeArray, 2, 12, 1) == 12);
  CHECK(ComputeZeroInitArrayLength(TexType::Tex3D, 1, 1, 16) == 16);
}

// ============================================================================
// 3. D2-P1-2: Render -> Resolve fusion boundary rules
// ============================================================================

struct ResolveCheckInput {
  uint32_t render_target_array_length = 0;
  uint32_t color_level = 0;
  uint32_t color_slice = 0;
  uint32_t color_depth_plane = 0;
  uint32_t color_key = 0;
  uint32_t src_key = 0;
  uint32_t src_fmt = 70; // RGBA8Unorm
  uint32_t dst_fmt = 70; // RGBA8Unorm
  ResolveFuseCandidate cand{};
};

bool
SimulateIsResolveSignatureMatched(const ResolveCheckInput &in) {
  if (in.render_target_array_length > 1)
    return false;
  if (in.color_level || in.color_slice || in.color_depth_plane)
    return false;
  ResolveFuseCandidate c = in.cand;
  if (c.same_allocation && in.color_key == in.src_key) {
    if (in.src_fmt != in.dst_fmt)
      return false;
    c.view_matched = true;
    return CanFuseRenderResolve(c);
  }
  return false;
}

void
TestRenderResolveBoundaries() {
  ResolveCheckInput base{};
  base.cand.fuse_enabled = true;
  base.cand.same_allocation = true;
  base.cand.color_store_is_store = true;
  base.cand.src_is_multisampled = true;
  base.cand.dst_is_single_sample = true;
  base.cand.full_size_match = true;

  // Baseline valid 2D non-layered resolve
  CHECK(SimulateIsResolveSignatureMatched(base));
  {
    auto ok = base;
    ok.render_target_array_length = 1;
    CHECK(SimulateIsResolveSignatureMatched(ok));
  }

  // Reject layered render pass
  {
    auto bad = base;
    bad.render_target_array_length = 2;
    CHECK(!SimulateIsResolveSignatureMatched(bad));
  }

  // Reject non-zero mip level, slice, or depth plane
  {
    auto bad = base;
    bad.color_level = 1;
    CHECK(!SimulateIsResolveSignatureMatched(bad));
  }
  {
    auto bad = base;
    bad.color_slice = 1;
    CHECK(!SimulateIsResolveSignatureMatched(bad));
  }
  {
    auto bad = base;
    bad.color_depth_plane = 1;
    CHECK(!SimulateIsResolveSignatureMatched(bad));
  }

  // Reject format mismatch when both views share key (e.g. fullView == 0)
  {
    auto bad = base;
    bad.color_key = 0;
    bad.src_key = 0;
    bad.src_fmt = 70; // RGBA8Unorm
    bad.dst_fmt = 71; // RGBA8Unorm_sRGB
    CHECK(!SimulateIsResolveSignatureMatched(bad));
  }
}

// ============================================================================
// 4. D2-P1-4: RenamableTexturePool::getNext(0) protection in trimLocked
// ============================================================================

struct PoolSlot {
  bool alive = false;
  uint64_t last_used_seq = 0;
  uint64_t alloc_retained_seq = 0;
};

struct FakeRenamablePool {
  std::vector<PoolSlot> slots;
  size_t active_idx = static_cast<size_t>(-1);
  uint64_t last_seq = 0;
  size_t current_index = 0;

  explicit FakeRenamablePool(size_t capacity) : slots(capacity) {}

  size_t getNext(uint64_t seq_id) {
    if (seq_id > last_seq) {
      last_seq = seq_id;
      current_index = 0;
    }
    const size_t idx = current_index++ % slots.size();
    if (!slots[idx].alive) {
      slots[idx].alive = true;
      slots[idx].alloc_retained_seq = 0;
    }
    slots[idx].last_used_seq = std::max(last_seq, seq_id);
    active_idx = idx;
    return idx;
  }

  // Mirrors OptDXMTWave10.patch RenamableTexturePool::trimLocked
  size_t trim(uint64_t coherent_seq_id, MemoryPressureTier pressure) {
    if (pressure < MemoryPressureTier::Warn)
      return 0;
    const size_t keep_idle = RenamableTexturePoolKeepIdle(pressure);
    std::vector<std::pair<uint64_t, size_t>> evictable;
    for (size_t i = 0; i < slots.size(); ++i) {
      if (!slots[i].alive)
        continue;
      const uint64_t alloc_seq = slots[i].alloc_retained_seq;
      if (slots[i].last_used_seq == 0 && alloc_seq == 0)
        continue;
      const bool is_active = (i == active_idx);
      if (ShouldEvictRenamableSlot(slots[i].last_used_seq, alloc_seq, coherent_seq_id, is_active, pressure)) {
        evictable.emplace_back(std::max(slots[i].last_used_seq, alloc_seq), i);
      }
    }
    if (evictable.size() <= keep_idle)
      return 0;
    const size_t drop_count = evictable.size() - keep_idle;
    std::sort(evictable.begin(), evictable.end());
    for (size_t k = 0; k < drop_count; ++k) {
      const size_t idx = evictable[k].second;
      slots[idx] = PoolSlot{};
    }
    return drop_count;
  }
};

void
TestRenamablePoolGetNextZero() {
  FakeRenamablePool pool(4);
  const size_t s0 = pool.getNext(0); // Created via init path before main queue retain
  CHECK(s0 == 0);
  CHECK(pool.slots[0].alive);
  CHECK(pool.slots[0].last_used_seq == 0);
  CHECK(pool.slots[0].alloc_retained_seq == 0);

  // Move active pointer away to slot 1 via getNext(0) again (not yet retained)
  const size_t s1 = pool.getNext(0);
  CHECK(s1 == 1);
  // Even under Critical pressure with coherent_seq_id=10, slot 0 MUST NOT be evicted!
  CHECK(pool.trim(10, MemoryPressureTier::Critical) == 0);
  CHECK(pool.slots[0].alive);
  CHECK(pool.slots[1].alive);

  // Move active pointer to slot 2 via getNext(0) (still unretained)
  const size_t s2 = pool.getNext(0);
  CHECK(s2 == 2);
  // Simulate real queue usage on slot 1 (retained at seq 5), while slot 0 remains
  // unretained (last_used_seq == 0 && alloc_retained_seq == 0).
  pool.slots[1].alloc_retained_seq = 5;
  // At coherent_seq_id=4, slot 1 is still in flight
  CHECK(pool.trim(4, MemoryPressureTier::Critical) == 0);
  CHECK(pool.slots[1].alive);
  // At coherent_seq_id=5, slot 1 is completed and MUST be evictable under Critical,
  // while unretained slot 0 and active slot 2 stay protected.
  CHECK(pool.trim(5, MemoryPressureTier::Critical) == 1);
  CHECK(!pool.slots[1].alive);
  CHECK(pool.slots[0].alive);
  CHECK(pool.slots[pool.active_idx].alive);
}

// ============================================================================
// 5. D2-P2-2: Resolve -> Clear requires exact attachment pointer equality
// ============================================================================

struct FakeView {
  void *allocation;
};

bool
ShouldDiscardResolveSrcOnClear(
    bool clear_dsv, const FakeView *clr_att, const FakeView *res_src, bool src_read_after,
    bool dims_match
) {
  return !clear_dsv && clr_att && clr_att == res_src && clr_att->allocation == res_src->allocation &&
         !src_read_after && dims_match;
}

void
TestResolveToClearAttachmentMatch() {
  int alloc_a = 1;
  int alloc_b = 2;
  FakeView v1{&alloc_a};
  FakeView v2_same_alloc_diff_view{&alloc_a};
  FakeView v3_diff_alloc{&alloc_b};

  CHECK(ShouldDiscardResolveSrcOnClear(false, &v1, &v1, false, true));
  // Different view on same allocation MUST NOT discard
  CHECK(!ShouldDiscardResolveSrcOnClear(false, &v2_same_alloc_diff_view, &v1, false, true));
  CHECK(!ShouldDiscardResolveSrcOnClear(false, &v3_diff_alloc, &v1, false, true));
  CHECK(!ShouldDiscardResolveSrcOnClear(true, &v1, &v1, false, true));
  CHECK(!ShouldDiscardResolveSrcOnClear(false, &v1, &v1, true, true));
}

// ============================================================================
// 6. D2-P2-3: Raw buffer clear suballocation byte offset -> uint index (>> 2)
// ============================================================================

uint32_t
ComputeRawBufferMetaOffset(uint32_t offset_x, uint64_t dst_sub_offset_bytes) {
  return offset_x + static_cast<uint32_t>(dst_sub_offset_bytes >> 2);
}

void
TestClearBufferSubOffsetIndex() {
  CHECK(ComputeRawBufferMetaOffset(0, 0) == 0);
  CHECK(ComputeRawBufferMetaOffset(5, 0) == 5);
  CHECK(ComputeRawBufferMetaOffset(0, 256) == 64);
  CHECK(ComputeRawBufferMetaOffset(10, 1024) == 266);
  // 4-byte aligned suballocation produces exact uint element offset (never 4x)
  CHECK(ComputeRawBufferMetaOffset(3, 16) == 7);
}

// ============================================================================
// 7. D2-P2-4: Clear threadgroup fallback {8, 4, 1} on unsupported / < 256 devices
// ============================================================================

struct Threadgroup {
  uint32_t x;
  uint32_t y;
  uint32_t z;
  bool operator==(const Threadgroup &o) const { return x == o.x && y == o.y && z == o.z; }
};

Threadgroup
SelectClearTG2D(bool supports_apple4, bool supports_mac1, bool supports_common2, bool env_legacy32) {
  const bool fallback = env_legacy32 || (!supports_apple4 && !supports_mac1 && !supports_common2);
  return fallback ? Threadgroup{8, 4, 1} : Threadgroup{16, 16, 1};
}

void
TestClearThreadgroupFallback() {
  CHECK(SelectClearTG2D(true, false, false, false) == (Threadgroup{16, 16, 1}));
  CHECK(SelectClearTG2D(false, true, false, false) == (Threadgroup{16, 16, 1}));
  CHECK(SelectClearTG2D(false, false, true, false) == (Threadgroup{16, 16, 1}));
  // Unsupported family falls back to 32 threads {8, 4, 1}
  CHECK(SelectClearTG2D(false, false, false, false) == (Threadgroup{8, 4, 1}));
  // Explicit DXMT_OPT_CLEAR_TG=32 overrides even on Apple4+
  CHECK(SelectClearTG2D(true, true, true, true) == (Threadgroup{8, 4, 1}));
}

} // namespace

int
main() {
  TestFinishCommandListDrain();
  TestMemorylessFallbackZeroInitArrayLength();
  TestRenderResolveBoundaries();
  TestRenamablePoolGetNextZero();
  TestResolveToClearAttachmentMatch();
  TestClearBufferSubOffsetIndex();
  TestClearThreadgroupFallback();

  if (g_failures != 0) {
    std::fprintf(stderr, "DeckDXMTWave10Test: %d failure(s)\n", g_failures);
    return 1;
  }
  std::printf("DeckDXMTWave10Test: ALL PASSED\n");
  return 0;
}
