// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Host unit tests for GuestOperatorNew.cpp + DeckOperatorNewReexec.inc.
#include "GuestOperatorNew.h"
#include <assert.h>
#include <malloc/malloc.h>
#include <new>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <atomic>
#include <thread>
#include <vector>

namespace {

enum {
    kGenerations = 3,
    kSlabSize = 4 * 1024 * 1024,
    kHeaderBytes = 32,
};

struct SlabHeader {
    uint32_t magic;
    uint32_t gen;
    size_t size;
    uint64_t pad;
    uint64_t pad2;
};

static_assert(sizeof(SlabHeader) == kHeaderBytes, "SlabHeader size");

alignas(16) static uint8_t slabPool[kGenerations][kSlabSize];
static std::atomic<size_t> slabOffset[kGenerations];
static std::atomic<uint32_t> simGen{1};
static std::atomic<int> activeGuestCalls{0};
static std::atomic<bool> inReexecCritical{false};
static std::atomic<int> genAllocs[kGenerations + 1];
static std::atomic<int> genDeletes[kGenerations + 1];
static std::atomic<int> badGenDeletes{0};

static bool pointerInSlab(const void *ptr, uint32_t *outGen) {
    uintptr_t addr = (uintptr_t)ptr;
    for (uint32_t g = 0; g < kGenerations; g++) {
        uintptr_t base = (uintptr_t)slabPool[g];
        if (addr >= base && addr < base + kSlabSize) {
            if (outGen) *outGen = g + 1;
            return true;
        }
    }
    return false;
}

static void *slabAlloc(size_t size) {
    assert(!inReexecCritical.load(std::memory_order_acquire));
    activeGuestCalls.fetch_add(1, std::memory_order_acq_rel);
    uint32_t gen = simGen.load(std::memory_order_acquire);
    assert(gen >= 1 && gen <= kGenerations);
    size_t aligned = (size + 15u) & ~size_t(15u);
    size_t total = kHeaderBytes + aligned;
    size_t off = slabOffset[gen - 1].fetch_add(total, std::memory_order_relaxed);
    assert(off + total <= kSlabSize);
    auto *hdr = reinterpret_cast<SlabHeader *>(slabPool[gen - 1] + off);
    hdr->magic = 0x51AB1234u;
    hdr->gen = gen;
    hdr->size = size;
    hdr->pad = 0;
    genAllocs[gen].fetch_add(1, std::memory_order_relaxed);
    activeGuestCalls.fetch_sub(1, std::memory_order_acq_rel);
    return slabPool[gen - 1] + off + kHeaderBytes;
}

static void *slabAllocNothrow(size_t size, const void *) {
    return slabAlloc(size);
}

static void slabFree(void *ptr) {
    assert(!inReexecCritical.load(std::memory_order_acquire));
    activeGuestCalls.fetch_add(1, std::memory_order_acq_rel);
    uint32_t curGen = simGen.load(std::memory_order_acquire);
    uint32_t ptrGen = 0;
    if (!pointerInSlab(ptr, &ptrGen) || ptrGen != curGen) {
        badGenDeletes.fetch_add(1, std::memory_order_relaxed);
        assert(0 && "stale or foreign pointer passed to guest operator delete");
    }
    auto *hdr = reinterpret_cast<SlabHeader *>(reinterpret_cast<uint8_t *>(ptr) - kHeaderBytes);
    assert(hdr->magic == 0x51AB1234u && hdr->gen == curGen);
    hdr->magic = 0xDEADBEEFu;
    genDeletes[curGen].fetch_add(1, std::memory_order_relaxed);
    activeGuestCalls.fetch_sub(1, std::memory_order_acq_rel);
}

} // namespace

int main(void) {
    // 1. Before adoption, global operator new/delete use host malloc.
    void *pre = operator new(48);
    assert(malloc_zone_from_ptr(pre) != nullptr);
    operator delete(pre);

    // 2. Enable re-exec tracking and adopt the simulated guest slab allocator.
    ng_operator_new_enable_reexec_tracking();
    ng_operator_new_adopt((void *)slabAlloc, (void *)slabAlloc, (void *)slabAllocNothrow,
                          (void *)slabFree, (void *)slabFree);
    assert(ng_operator_new_forwarded());

    // Normal Gen-1 allocations (including std::string heap growth > 128 bytes).
    std::string *gen1String = new std::string();
    gen1String->assign(200, 'A');
    assert(pointerInSlab(gen1String, nullptr));
    assert(pointerInSlab(gen1String->data(), nullptr));

    void *g1Plain = operator new(64);
    void *g1Array = operator new[](80);
    void *g1Nothrow = operator new(32, std::nothrow);
    assert(malloc_zone_from_ptr(g1Plain) == nullptr);
    assert(malloc_zone_from_ptr(g1Array) == nullptr);
    assert(malloc_zone_from_ptr(g1Nothrow) == nullptr);
    operator delete(g1Plain);
    operator delete[](g1Array);
    operator delete(g1Nothrow);
    assert(genDeletes[1].load() == 3);

    // Keep live Gen-1 slab pointers across re-exec.
    void *g1KeepA = operator new(64);
    void *g1KeepB = operator new[](96);
    void *g1KeepC = operator new(24, std::nothrow);
    assert(pointerInSlab(g1KeepA, nullptr));
    assert(pointerInSlab(g1KeepB, nullptr));
    assert(pointerInSlab(g1KeepC, nullptr));

    // Interleaved stress in Gen 1 across shards (triggers growth + backward-shift deletion).
    std::vector<void *> liveStress;
    liveStress.reserve(1024);
    for (int i = 0; i < 2600; i++) {
        void *p = operator new(32 + (size_t)(i & 31));
        if ((i % 3) == 0) {
            liveStress.push_back(p);
        } else {
            operator delete(p);
        }
    }

    // 3. Concurrent worker thread stress while entering re-exec pause.
    std::atomic<bool> stopWorker{false};
    std::thread worker([&]() {
        for (int iter = 0; iter < 4000 && !stopWorker.load(std::memory_order_acquire); iter++) {
            void *p = operator new(40);
            operator delete(p);
            std::this_thread::yield();
        }
    });
    std::this_thread::yield();

    ng_operator_new_begin_reexec();
    inReexecCritical.store(true, std::memory_order_release);
    assert(activeGuestCalls.load(std::memory_order_acquire) == 0);

    // During pause: operator new falls back to host malloc; operator delete
    // frees malloc blocks and safely drops retired slab pointers.
    void *pausedMalloc = operator new(64);
    assert(malloc_zone_from_ptr(pausedMalloc) != nullptr);
    operator delete(pausedMalloc);
    void *g1DroppedWhilePaused = operator new(48);
    assert(malloc_zone_from_ptr(g1DroppedWhilePaused) != nullptr);
    operator delete(g1DroppedWhilePaused);
    int g1DelBefore = genDeletes[1].load();
    operator delete(g1KeepC);
    assert(genDeletes[1].load() == g1DelBefore);

    // Advance simulated guest slab to Generation 2.
    simGen.store(2, std::memory_order_release);
    inReexecCritical.store(false, std::memory_order_release);
    ng_operator_new_end_reexec();

    stopWorker.store(true, std::memory_order_release);
    worker.join();

    // 4. Destroy surviving Gen-1 allocations in Gen 2: guest operator delete
    // must NOT be called for any Gen-1 pointer.
    int g2DelBefore = genDeletes[2].load();
    operator delete(g1KeepA);
    operator delete[](g1KeepB);
    for (void *p : liveStress) operator delete(p);
    delete gen1String;
    assert(genDeletes[2].load() == g2DelBefore);
    assert(badGenDeletes.load() == 0);

    // 5. Gen-2 allocations and direct Gen-2 slab pointer free normally.
    void *g2Plain = operator new(64);
    void *g2Array = operator new[](64);
    void *g2Direct = slabAlloc(48);
    void *g2Keep = operator new(64);
    operator delete(g2Plain);
    operator delete[](g2Array);
    operator delete(g2Direct);
    assert(genDeletes[2].load() == g2DelBefore + 3);

    // 6. Transition Gen 2 -> Gen 3: Gen-2 survivor skipped, Gen-3 frees normally.
    ng_operator_new_begin_reexec();
    simGen.store(3, std::memory_order_release);
    ng_operator_new_end_reexec();
    int g3DelBefore = genDeletes[3].load();
    operator delete(g2Keep);
    assert(genDeletes[3].load() == g3DelBefore);
    void *g3Plain = operator new(64);
    operator delete(g3Plain);
    assert(genDeletes[3].load() == g3DelBefore + 1);
    assert(badGenDeletes.load() == 0);

    puts("PASS: GuestOperatorNew generation tracking, pause/drain, malloc fallback and re-exec safety");
    return 0;
}
