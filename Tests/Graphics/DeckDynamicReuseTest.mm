// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Compile the restored DynamicBuffer, including its actual mutex scopes,
// pressure registry, fence comparisons, reserve parser and census counters.
// Only the resource/device boundary is replaced for the macOS host.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <atomic>
#include <cassert>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <time.h>
#include <vector>
#include "rc/util_rc_ptr.hpp"
#include "util_flags.hpp"

#define WINEMETAL_API extern "C"
#define DXMT_IOS 1
#ifndef TEST_NON_PE
#define _WIN64 1
#endif
template <typename... Args> static void consumeLog(const Args &...) {}
#define ERR(...) consumeLog(__VA_ARGS__)
namespace WMT { struct Device; }

namespace dxmt {
namespace env {
static std::string getEnvVar(const char *name) {
  auto v = std::getenv(name);
  return v ? v : "";
}
}

static thread_local int locked;
struct mutex {
  std::mutex m;
  void lock() { m.lock(); ++locked; }
  void unlock() { --locked; m.unlock(); }
};

static id<MTLDevice> device;
static const std::vector<uint8_t> upload(64 * 1024, 0x5a);
static bool copyPayload;
static std::atomic<uint64_t> retired{0}, live{0};
#include "allocation_flags.hpp"
struct BufferAllocation {
  std::atomic_uint refs{0};
  uint64_t census_bytes_, fence = 0;
  id<MTLBuffer> metal;
  uint32_t stride, slices;
  explicit BufferAllocation(uint64_t n, uint32_t count = 1)
      : census_bytes_(count > 1 ? ((n + 255) & ~255ull) * count : std::max<uint64_t>(n, 256)),
        stride(uint32_t(census_bytes_ / count)), slices(count) {
    assert(!locked);
    ++live;
    if (device) {
      metal = [device newBufferWithLength:census_bytes_ options:MTLResourceStorageModeShared];
      assert(metal);
    }
  }
  void incRef() { ++refs; }
  void decRef() { if (--refs == 0) delete this; }
  void *mappedMemory(uint32_t i) {
    assert(i < slices);
    return static_cast<uint8_t *>(metal.contents) + stride * i;
  }
  bool hasSuballocatoin(uint32_t i) { return i < slices; }
  ~BufferAllocation() {
    assert(!locked && fence <= retired.load());
    --live;
  }
};
struct Buffer {
  uint64_t bytes;
  Rc<BufferAllocation> initial;
  explicit Buffer(uint64_t n) : bytes(n), initial(new BufferAllocation(n)) {}
  uint64_t length() { return bytes; }
  BufferAllocation *current() { return initial.ptr(); }
  Rc<BufferAllocation> allocate(Flags<BufferAllocationFlag>, const char *, uint32_t count = 1) {
    return new BufferAllocation(bytes, count);
  }
};
enum class TextureAllocationFlag : uint32_t {};
struct TextureAllocation {
  void *mappedMemory = nullptr;
  void incRef() {}
  void decRef() {}
};
struct Texture {
  TextureAllocation *current() { return nullptr; }
  Rc<TextureAllocation> allocate(Flags<TextureAllocationFlag>) { return {}; }
};
} // namespace dxmt

#include "dxmt_dynamic.cpp"

namespace dxmt {
MemCensus g_mem_census{};
LiveCount g_live_dynbuf{};
DynStat g_dyn_stats[DYN_CENSUS_SLOTS]{};
std::atomic<uint32_t> g_dyn_next_id{0};
std::atomic<uint64_t> g_trim_total_n{0}, g_trim_total_bytes{0}, g_trim_regret{0};
void mem_census_report(const char *) {}
} // namespace dxmt

using namespace dxmt;
using Tier = opt::MemoryPressureTier;
using Flag = BufferAllocationFlag;

struct Stream {
  Buffer buffer;
  DynamicBuffer dynamic;
  unsigned subwrites = 0;
#ifdef TEST_SLICES
  explicit Stream(uint64_t bytes = 7168, Flags<Flag> flags = Flag::GpuManaged, bool plain = false)
      : buffer(bytes), dynamic(&buffer, flags, plain) { buffer.initial = nullptr; }
#else
  explicit Stream(uint64_t bytes = 7168, Flags<Flag> flags = Flag::GpuManaged)
      : buffer(bytes), dynamic(&buffer, flags) { buffer.initial = nullptr; }
#endif

  // Same order as ImmediateContextBase::UpdateDynamicBufferFast for a
  // full update. Track the fence independently of the FIFO.
  bool rename(uint64_t seq, uint64_t coherent) {
#ifdef TEST_SLICES
    if (auto sub = dynamic.nextSuballocation()) {
      assert(dynamic.immediateName()->hasSuballocatoin(sub));
      assert(dynamic.immediateSuballocation() == sub);
      ++subwrites;
      return false; // a slice write is not a physical FIFO hit
    }
#endif
    bool fresh = false;
    auto allocation = dynamic.allocate(coherent, &fresh);
    assert(allocation.ptr() && allocation->fence <= coherent);
    assert(fresh == (allocation->fence == 0));
    dynamic.immediateName()->fence = seq;
    dynamic.updateImmediateName(seq, std::move(allocation), 0, false);
    if (copyPayload) {
      assert(buffer.bytes <= upload.size());
      std::memcpy(dynamic.immediateMappedMemory(), upload.data(), buffer.bytes);
    }
    return !fresh;
  }
  unsigned burst(unsigned n, uint64_t seq, uint64_t coherent) {
    unsigned hits = 0;
    for (unsigned i = 0; i < n; ++i)
      hits += rename(seq, coherent);
    return hits;
  }
};

static unsigned runPair(Tier tier, unsigned count, unsigned bytes = 7168,
                        Flags<Flag> flags = Flag::GpuManaged, uint64_t age = 0) {
  DynamicBuffer::setPressureTier(tier);
  retired = 0;
  Stream s(bytes, flags);
  assert(s.burst(count, 1, 0) == 0);
  retired = 1 + age;
  unsigned hits = s.burst(count, 2 + age, retired);
  retired = 2 + age;
  return hits;
}

#if defined(TEST_PERIODIC) && !defined(TEST_NON_PE)
using Window = opt::DynamicReuseWindow;

static void checkSweeps() {
  DynamicBuffer::setPressureTier(Tier::Warn);
  retired = 0;
  Stream s;
  assert(!s.burst(132, 1, 0));
  retired = 1;
  assert(s.rename(2, 1));
  assert(Window::reservedBytes() == 123 * 7168);
  assert(!DynamicBuffer::trimAll(1, Tier::Warn, true));
  // An unchanged warning does not refresh the timestamp of a dormant stream.
  retired = 2 + Window::maxAge;
  assert(DynamicBuffer::trimAll(retired, Tier::Warn, true) == 124);
  assert(!Window::reservedBytes());
  assert(s.burst(132, 20, retired) == 8);
  retired = 20;
  assert(s.rename(21, 20));
  assert(DynamicBuffer::trimAll(20, Tier::Warn) == 123);
  assert(!Window::reservedBytes());
  assert(DynamicBuffer::trimAll(20, Tier::Critical, true) == 8);
  retired = 21;
  assert(DynamicBuffer::trimAll(21, Tier::Terminal) == 1);
}

static void checkTemporaryLag() {
  // One fenced miss need not mean inactivity. Only a previous successful
  // pop can protect the burst. A forced sweep must revoke that permission.
  retired = 0;
  DynamicBuffer::setPressureTier(Tier::Warn);
  Stream s;
  assert(!s.burst(132, 1, 0));
  retired = 1;
  assert(s.burst(133, 2, 1) == 132);
  retired = 2;
  assert(!DynamicBuffer::trimAll(2, Tier::Warn, true));
  assert(s.burst(133, 3, 2) == 133);
  assert(!DynamicBuffer::trimAll(2, Tier::Warn));
  retired = 3;
  assert(DynamicBuffer::trimAll(3, Tier::Warn, true) == 125);
}

static void checkCommandLists() {
  retired = 0;
  DynamicBuffer::setPressureTier(Tier::Warn);
  Stream s;
  auto loan = s.dynamic.allocate(0);
  s.dynamic.immediateName()->fence = 1;
  s.dynamic.updateImmediateName(1, Rc(loan), 0, true);
  // A replaced command-list-owned name must not enter the FIFO until
  // recycle() returns ownership, even when the earlier fence has passed.
  s.dynamic.updateImmediateName(2, s.dynamic.allocate(0), 0, false);
  loan->fence = 3;
  s.dynamic.recycle(3, std::move(loan));
  retired = 2;
  assert(s.dynamic.trim(2, Tier::Critical) == 1);
  assert(!s.rename(4, 2));
  retired = 3;
  assert(s.rename(4, 3));
  retired = 4;
  assert(s.dynamic.trim(4, Tier::Critical) == 2);

  // Recycling a name still bound releases the extra owner, not the name.
  auto current = s.dynamic.allocate(4);
  s.dynamic.immediateName()->fence = 5;
  s.dynamic.updateImmediateName(5, Rc(current), 0, true);
  s.dynamic.recycle(5, std::move(current));
  retired = 5;
  assert(s.dynamic.trim(5, Tier::Critical) == 1);
  assert(!s.rename(6, 5));
  retired = 6;
  assert(s.dynamic.trim(6, Tier::Critical) == 1);
}

static void checkLimits() {
  assert(!Window::reservedBytes());
  DynamicBuffer::setPressureTier(Tier::Warn);
  retired = 0;
  {
    Stream a(65536), b(65536);
    assert(!a.burst(1000, 1, 0) && !b.burst(1000, 1, 0));
    retired = 1;
    assert(a.rename(2, 1) && b.rename(2, 1));
    assert(Window::reservedBytes() == Window::warnBytes);
    assert(b.burst(16, 2, 1) == 8);
    assert(a.dynamic.trim(1, Tier::Critical) == Window::warnBytes / 65536 + 8);
    assert(!Window::reservedBytes());
    retired = 2;
    assert(b.rename(3, 2));
    assert(Window::reservedBytes() == 8 * 65536);
    retired = 3;
  }
  assert(!Window::reservedBytes());
  {
    // A long fenced tail must not reserve credit. Expose only ten names.
    retired = 0;
    Stream s;
    assert(!s.burst(10, 1, 0) && !s.burst(2000, 5, 0));
    retired = 1;
    assert(s.rename(6, 1));
    assert(Window::reservedBytes() == 7168);
    assert(s.burst(10, 6, 1) == 9);
    assert(!Window::reservedBytes());
    retired = 6;
  }
  {
    // An old head must not evict a newer, fully completed batch.
    retired = 0;
    Stream s;
    assert(!s.burst(40, 1, 0));
    assert(!s.burst(128, 11, 0));
    retired = 11;
    assert(s.burst(170, 12, retired) == 129);
    retired = 12;
  }
  {
    retired = 0;
    Stream s;
    assert(!s.burst(521, 1, 0));
    retired = 1;
    assert(s.rename(2, 1));
    const auto full = Window::reservedBytes();
    assert(full == 512 * 7168);
    assert(s.burst(128, 2, 1) == 128);
    assert(Window::reservedBytes() == full * 3 / 4);
    retired = 2;
  }
  assert(!Window::reservedBytes());
  assert(runPair(Tier::Warn, 2000, 65536) == 9 + Window::warnBytes / 65536);
  assert(runPair(Tier::Normal, 2000, 65536) == 65 + Window::normalBytes / 65536);
}

static void checkTrace() {
  // Trace an instance past the old fixed census table and exercise all
  // three trim callers. The diagnostic must also work in legacy mode.
  g_dyn_next_id = DYN_CENSUS_SLOTS;
  DynamicBuffer::setPressureTier(Tier::Warn);
  retired = 0;
  Stream s;
  assert(!s.burst(132, 1, 0));
  retired = 1;
  assert(s.burst(132, 2, 1) == 9);
  retired = 2;
  assert(DynamicBuffer::trimAll(2, Tier::Warn, true) == 124);
  assert(DynamicBuffer::trimAll(2, Tier::Critical) == 8);
  const auto &w = reuseStats[1][1];
  assert(w.hit == 9 && w.empty == 1 && w.fenced == 254);
  assert(w.on_alloc == 123 && w.on_poll == 124 && w.forced == 0);
  assert(w.base_max == 8 && w.keep_max == 8 && w.ready_max == 132 && w.pending_max == 131);
  assert(reuseStats[2][1].forced == 8);
  reportReuse(121);
}

static void checkThreads() {
  retired = 1;
  DynamicBuffer::setPressureTier(Tier::Warn);
  std::atomic<bool> start{false};
  std::vector<std::thread> workers;
  for (unsigned tid = 0; tid < 6; ++tid) {
    workers.emplace_back([&, tid] {
      while (!start.load()) std::this_thread::yield();
      for (unsigned n = 0; n < 40; ++n) {
        Stream s((tid + 1) * 8192);
        for (unsigned i = 0; i < 512; ++i)
          s.rename(1, 0);
        s.burst(20, 1, 1);
        assert(Window::reservedBytes() <= Window::warnBytes);
      }
    });
  }
  start = true;
  for (unsigned n = 0; n < 200; ++n) {
    DynamicBuffer::trimAll(1, n % 3 == 0 ? Tier::Critical : Tier::Warn, n % 2);
    std::this_thread::yield();
  }
  for (auto &t : workers)
    t.join();
  assert(!Window::reservedBytes());
}
#endif

#ifdef TEST_SLICES
static void checkSlices(bool enabled) {
  for (auto tier : {Tier::Normal, Tier::Warn, Tier::Critical, Tier::Terminal}) {
    DynamicBuffer::setPressureTier(tier);
    for (unsigned size : {256, 4095, 4096, 4097, 4112, 7168, 7936, 8192, 8208, 16384, 16400}) {
      retired = 0;
      Stream s(size, Flag::GpuManaged, true);
      constexpr unsigned n = 2360;
      const bool pack = enabled && size >= 4096 && size <= 16384 && !(size & 15) && tier != Tier::Terminal;
      const auto stride = Window::sliceStride(size);
      const unsigned count = pack ? std::min(8u, 65536u / stride) : 1u;
      // At the threshold the first packed object is minted. Every logical
      // write has a distinct (page, offset) pair within that fence.
      assert(!s.burst(Window::minPending, 1, 0));
      assert(s.subwrites == 0);
      assert(!s.burst(n - Window::minPending, 1, 0));
      const unsigned owned = n - Window::minPending;
      assert(s.subwrites == owned - (owned + count - 1) / count);
      assert(s.dynamic.immediateName()->slices == count);
      if (pack) {
        assert(s.dynamic.immediateName()->stride == stride);
        assert(s.dynamic.immediateName()->census_bytes_ <= 65536);
      }
      retired = 1;
      const auto hits = s.burst(n, 2, 1);
      assert(hits >= 1);
      if (tier >= Tier::Critical)
        assert(!Window::reservedBytes() && hits == 1);
      else if (pack)
        assert(hits > 1 && Window::reservedBytes() <=
               (tier == Tier::Warn ? Window::warnBytes : Window::normalBytes));
      retired = 2;
    }
  }
  assert(!Window::reservedBytes());
  retired = 0;
  DynamicBuffer::setPressureTier(Tier::Normal);
  Stream ordinary, other(7168, Flag::CpuWriteCombined, true);
  ordinary.burst(128, 1, 0);
  other.burst(128, 1, 0);
  assert(!ordinary.subwrites && !other.subwrites);
  retired = 1;
  if (!enabled) return;
  Stream deferred(7168, Flag::GpuManaged, true);
  deferred.burst(17, 2, 1);
  auto page = deferred.dynamic.allocate(1);
  assert(page->hasSuballocatoin(7));
  deferred.dynamic.updateImmediateName(2, Rc(page), 1, true);
  assert(!deferred.dynamic.nextSuballocation());
  deferred.dynamic.recycle(2, std::move(page));
  assert(deferred.dynamic.nextSuballocation() == 2);

  // A list can lose its last reference on the encoding thread while the
  // immediate context is checking whether it may append to the current page.
  for (unsigned attempt = 0; attempt < 32; ++attempt) {
    auto concurrent = deferred.dynamic.allocate(1);
    assert(concurrent->hasSuballocatoin(7));
    deferred.dynamic.updateImmediateName(2, Rc(concurrent), 1, true);
    std::thread releaseList([&] {
      deferred.dynamic.recycle(2, std::move(concurrent));
    });
    const auto during = deferred.dynamic.nextSuballocation();
    assert(during == 0 || during == 2);
    releaseList.join();
    assert(deferred.dynamic.nextSuballocation() == (during ? 3 : 2));
  }
  retired = 2;
}
#endif

static void check(const std::string &mode) {
#ifdef TEST_SLICES
  if (mode == "slices" || mode == "noslices") {
    checkSlices(mode == "slices");
    return;
  }
  // Probe eligible DEFAULT constant buffers too. The FIFO checks below
  // use ordinary buffers, which cannot be packed in any configuration.
  if (mode == "auto" || mode == "remote")
    checkSlices(false);
#endif
#if defined(TEST_PERIODIC) && !defined(TEST_NON_PE)
  if (mode == "trace") {
    checkTrace();
    return;
  }
  if (mode == "budget") {
    assert(runPair(Tier::Warn, 800) == 586);
    assert(runPair(Tier::Normal, 800) == 586);
    assert(runPair(Tier::Warn, 132, 65536) == 65);
    return;
  }
  if (mode == "burst") {
    checkSweeps();
    checkCommandLists();
    checkTemporaryLag();
    checkLimits();
    checkThreads();
  }
#endif
  const bool enabled = mode == "burst" || mode == "auto";
  const bool large = mode == "burst" || mode == "legacy" || mode == "remote";
  assert(runPair(Tier::Warn, 132) == (enabled ? 132u : 9u));
  assert(runPair(Tier::Normal, 132) == (enabled || large ? 132u : 65u));
  assert(runPair(Tier::Critical, 132) == 1);
  assert(runPair(Tier::Terminal, 132) == 1);
  assert(runPair(Tier::Warn, 132, 7168, Flag::GpuManaged, 10) == 9);
  assert(runPair(Tier::Warn, 132, 7168, Flag::GpuManaged, 9) == (enabled ? 132u : 9u));
  assert(runPair(Tier::Warn, 132, 65537) == 9);
  assert(runPair(Tier::Warn, 132, 65536) == (enabled ? 132u : 9u));
  for (Flags<Flag> f : {Flags<Flag>(Flag::GpuPrivate), Flags<Flag>(Flag::GpuManaged, Flag::GpuReadonly),
                        Flags<Flag>(Flag::CpuWriteCombined, Flag::SuballocateFromOnePage)})
    assert(runPair(Tier::Warn, 132, 7168, f) == 9);
  if (!enabled)
    return;
  assert(runPair(Tier::Warn, 800) == 800);
  assert(runPair(Tier::Normal, 800) == 800);
  assert(runPair(Tier::Warn, 4098, 128) == 4097u);

  // Mix two fences. A sweep must drop exactly the completed surplus and
  // leave every unfinished entry intact. The registry releases outside locks.
  retired = 0;
  DynamicBuffer::setPressureTier(Tier::Warn);
  Stream s;
  assert(!s.burst(132, 10, 0) && !s.burst(32, 11, 0));
  retired = 10;
  assert(s.rename(12, 10));
  assert(DynamicBuffer::trimAll(10, Tier::Warn) == 123);
  assert(!s.dynamic.trim(10, Tier::Warn));
  assert(s.burst(9, 12, 10) == 8);
  retired = 11;
  assert(s.dynamic.trim(11, Tier::Critical) == 32);
  retired = 12;
  assert(DynamicBuffer::trimAll(12, Tier::Terminal) == 10);
}

// Measured resource events contain release runs around 1,710, 148, 78,
// 62, ... names. They don't contain the original FIFO identities. Compare
// several demand shapes at the same number of updates and label them models.
static std::vector<unsigned> profile(const std::string &name) {
  if (name == "even" || name == "interleaved")
    return std::vector<unsigned>(18, 132);
  if (name == "single")
    return {2376};
  if (name == "skew" || name == "jitter" || name == "spikes" || name == "scatter")
    return {1719, 157, 87, 71, 71, 71, 43, 28, 18, 11, 30, 10, 10, 10, 10, 10, 10, 10};
  if (name == "small")
    return std::vector<unsigned>(396, 6);
  std::abort();
}

static size_t routineSweep(uint64_t coherent, Tier pressure) {
#ifdef TEST_PERIODIC
  return DynamicBuffer::trimAll(coherent, pressure, true);
#else
  return DynamicBuffer::trimAll(coherent, pressure);
#endif
}

static void bench(std::string shape, unsigned tier, unsigned frames, unsigned bytes,
                  unsigned lag, unsigned interval) {
  using Clock = std::chrono::steady_clock;
  auto counts = profile(shape);
  const auto base = counts;
  uint32_t seed = 0x6750abcdu;
  auto next = [&](unsigned n) {
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed % n;
  };
  const uint64_t initialAllocated = device.currentAllocatedSize;
  DynamicBuffer::setPressureTier(Tier(tier));
  std::vector<std::unique_ptr<Stream>> buffers;
  unsigned perFrame = 0;
  for (unsigned j = 0; j < counts.size(); ++j) {
    const unsigned length = shape == "scatter" && j > 0
                                ? 256 * (1 + next(48)) : bytes;
    buffers.emplace_back(std::make_unique<Stream>(length));
    perFrame += counts[j];
  }
  std::vector<double> times;
  uint64_t threadTime = 0;
  unsigned long long hits = 0, drops = 0, sweeps = 0, high = 0, requests = 0;
  uint64_t completed = 0, sumLive = 0, peakAllocated = 0, sumAllocated = 0;
  constexpr int warmup = 6;
  for (int i = -warmup; i < int(frames); ++i) {
    @autoreleasepool {
      const uint64_t seq = uint64_t(i + warmup) * 3 + 1;
      const bool jitter = shape == "jitter" || shape == "scatter";
      const unsigned delay = jitter ? 1 + next(lag) : lag;
      completed = std::max(completed, seq > delay ? seq - delay : 0);
      const uint64_t coherent = completed;
      if (jitter || shape == "spikes") {
        perFrame = 0;
        for (size_t j = 0; j < counts.size(); ++j) {
          // Deterministic +/-20% demand, or a switch between heavy and
          // almost idle. Fence progress stays monotonic, even across stalls.
          counts[j] = jitter ? base[j] * (80 + next(41)) / 100
                             : ((i + warmup) % 80 < 40 ? base[j] : (base[j] + 49) / 50);
          perFrame += counts[j];
        }
      }
      retired = coherent;
      const auto before = g_trim_total_n.load();
      const auto startCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
      const auto start = Clock::now();
      const unsigned sweep = interval && i >= 0 && (i + 1) % interval == 0
                                 ? routineSweep(coherent, Tier(tier)) : 0;
      unsigned reused = 0;
      if (shape == "interleaved") {
        for (unsigned j = 0; j < counts.front(); ++j)
          for (auto &s : buffers)
            reused += s->rename(seq, coherent);
      } else {
        for (unsigned j = 0; j < counts.size(); ++j)
          reused += buffers[j]->burst(counts[j], seq, coherent);
      }
      const auto end = Clock::now();
      if (i >= 0) {
        threadTime += clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - startCPU;
        times.push_back(std::chrono::duration<double, std::milli>(end - start).count());
        requests += perFrame;
        hits += reused;
        drops += g_trim_total_n.load() - before;
        sweeps += sweep;
        high = std::max<unsigned long long>(high, live.load());
        sumLive += live.load();
        const uint64_t allocated = device.currentAllocatedSize;
        const uint64_t delta = allocated > initialAllocated ? allocated - initialAllocated : 0;
        peakAllocated = std::max(peakAllocated, delta);
        sumAllocated += delta;
      }
    }
  }
  retired = UINT64_MAX;
  std::sort(times.begin(), times.end());
  double mean = 0;
  for (double ms : times)
    mean += ms / frames;
  assert(requests > 0);
  std::printf("%s,%u,%u,%u,%u,%u,%.3f,%.4f,%.3f,%.3f,%.3f,%llu,%.3f,%.3f,%.3f,%.6f,%.6f,%.6f,%.6f\n",
              shape.c_str(), tier, frames, bytes, lag, interval, double(requests) / frames, hits * 100.0 / requests,
              double(requests - hits) / frames, double(drops - sweeps) / frames, double(sweeps) / frames, high,
              double(sumLive) / frames, peakAllocated / 1048576.0, sumAllocated / (1048576.0 * frames),
              mean, times[times.size() / 2], times[(times.size() * 99 - 1) / 100],
              threadTime / (frames * 1e6));
}

static void gpuCheck() {
  // Retain three submissions in flight. Reusing an unfinished name would
  // corrupt an earlier readback even if refcount accounting happened to pass.
  constexpr unsigned n = 132, length = 7168, depth = 3, frames = 24;
  auto queue = [device newCommandQueue];
  id<MTLCommandBuffer> pending[depth] = {};
  id<MTLBuffer> dst[depth] = {};
  assert(queue);
  for (auto &b : dst) {
    b = [device newBufferWithLength:n * length options:MTLResourceStorageModeShared];
    assert(b);
  }
  auto finish = [&](unsigned seq) {
    const unsigned slot = seq % depth;
    [pending[slot] waitUntilCompleted];
    assert(pending[slot].status == MTLCommandBufferStatusCompleted);
    const auto *words = static_cast<const uint32_t *>(dst[slot].contents);
    for (unsigned j = 0; j < n * length / 4; ++j)
      assert(words[j] == (seq << 24) + j);
    pending[slot] = nil;
    retired = seq;
  };
  DynamicBuffer::setPressureTier(Tier::Warn);
#ifdef TEST_SLICES
  Stream stream(length, Flag::GpuManaged, true);
#else
  Stream stream;
#endif
  unsigned hits = 0;
  for (unsigned seq = 1; seq <= frames; ++seq) {
    @autoreleasepool {
      if (seq > depth)
        finish(seq - depth);
      if (seq % 7 == 0)
        DynamicBuffer::trimAll(retired, Tier::Warn);
      const unsigned slot = seq % depth;
      auto cmd = [queue commandBuffer];
      auto encoder = [cmd blitCommandEncoder];
      for (unsigned j = 0; j < n; ++j) {
        hits += stream.rename(seq, retired);
        id<MTLBuffer> src = stream.dynamic.immediateName()->metal;
        auto *words = static_cast<uint32_t *>(stream.dynamic.immediateMappedMemory());
        const NSUInteger offset = stream.dynamic.immediateSuballocation() * stream.dynamic.immediateName()->stride;
        for (unsigned k = 0; k < length / 4; ++k)
          words[k] = (seq << 24) + j * (length / 4) + k;
        [encoder copyFromBuffer:src sourceOffset:offset toBuffer:dst[slot]
              destinationOffset:j * length size:length];
      }
      [encoder endEncoding];
      pending[slot] = cmd;
      [cmd commit];
    }
  }
  for (unsigned seq = frames - depth + 1; seq <= frames; ++seq)
    finish(seq);
  assert(hits > 0);
  if (std::getenv("DXMT_DYN_SLICES")) assert(stream.subwrites > 0);
  std::printf("Metal readback verified %u bytes, %u FIFO hits and %u subwrites in %u updates\n",
              n * length * frames, hits, stream.subwrites, n * frames);
}

int main(int argc, char **argv) {
  assert(argc >= 2);
  @autoreleasepool {
    const std::string mode = argv[1];
    copyPayload = mode == "upload";
    if (mode == "gpu" || mode == "metal" || copyPayload) {
      device = MTLCreateSystemDefaultDevice();
      assert(device);
    }
    if (mode == "gpu")
      gpuCheck();
    else if (mode == "metal" || mode == "cpu" || copyPayload) {
      assert(argc == 8);
      bench(argv[2], std::stoul(argv[3]), std::stoul(argv[4]), std::stoul(argv[5]),
            std::stoul(argv[6]), std::stoul(argv[7]));
    } else {
      check(mode);
    }
    assert(live == 0);
  }
  return 0;
}
