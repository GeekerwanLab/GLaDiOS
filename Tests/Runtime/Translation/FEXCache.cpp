// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Compare callback order, page ownership and per-thread state. The test
// uses a host mutex and records unlinks without executing translated code.
#include <FEXCore/Utils/TypeDefines.h>
#include <FEXCore/fextl/deque.h>
#include <FEXCore/fextl/list.h>
#include <FEXCore/fextl/map.h>
#include <FEXCore/fextl/robin_map.h>
#include <FEXCore/fextl/robin_set.h>
#include <FEXCore/fextl/set.h>
#include <FEXCore/fextl/vector.h>
#include <algorithm>
#include <array>
#include <cassert>
#include <cstdlib>
#include <cstring>
#include <cstdio>
#include <memory_resource>
#include <mutex>
#include <random>
#include <set>
#include <span>
#include <sys/mman.h>
#include <utility>
#include <vector>

static unsigned allocations, live;
static size_t largest;
namespace FEXCore::Allocator {
void* aligned_alloc(size_t align, size_t size) {
    void *ptr = nullptr;
    ++allocations;
    ++live;
    largest = std::max(largest, size);
    if (::posix_memalign(&ptr, std::max(align, sizeof(void*)), size)) std::abort();
    return ptr;
}
void aligned_free(void *p) {
    if (p) --live;
    std::free(p);
}
}
namespace fextl {
[[noreturn]] void ReportAllocationFailure(size_t, size_t) { std::abort(); }
}
namespace FEXCore::Context {
struct ExitFunctionLinkData { unsigned id; };
using BlockDelinkerFunc = void (*)(ExitFunctionLinkData*);
}
using LookupCacheWriteLockToken = std::unique_lock<std::mutex>;
struct TestLock {
    std::mutex lock;
    auto AcquireWriteLock() { return LookupCacheWriteLockToken(lock); }
};
template<class Map, class Memo, class Secondary> struct Tables {
    Map *Shared;
    Memo memo;
    Secondary alt;
    Memo *BcdRecent = nullptr;
    Secondary *BcdAlt = nullptr;
    fextl::map<uint64_t, fextl::robin_set<uint64_t>> CachedCodePages;
    struct LookupCacheEntry { uintptr_t HostCode, GuestCode; };
    static constexpr size_t MIN_L1_ENTRIES = 8192, VirtualMemSize = 65536;
    std::vector<LookupCacheEntry> l1, l2;
    uintptr_t L1Pointer, L1PointerMask = 131071, PagePointer;
    uintptr_t pointers[16] {};
    bool Dynamic = true;
    bool DynamicL1Cache() const { return Dynamic; }
    bool DisableL2Cache() const { return l2.empty(); }
    Tables(Map *map, bool full) : Shared(map), l1(131072), l2(full ? VirtualMemSize : 0),
        L1Pointer((uintptr_t)l1.data()), PagePointer((uintptr_t)pointers) {
        if (full) {
            for (size_t i = 0; i < 16; ++i) pointers[i] = (uintptr_t)&l2[i * 4096];
        } else {
            BcdRecent = &memo;
            BcdAlt = &alt;
        }
    }
};

#define FEX_IOS_HOST 1
#define _WIN32 1
#include "cache_methods.h"
#undef _WIN32

#ifdef FEX_GUEST_WINDOW
constexpr uint64_t base = 0x10000000;
#else
constexpr uint64_t base = 0x71f0000000;
#endif
using Link = FEXCore::Context::ExitFunctionLinkData;
static std::array<Link, 1536> records;
static std::vector<unsigned> removed;
static void unlinkGuest(Link *link) { removed.push_back(link->id); }

template<class Local>
static void install(Local& local, unsigned slot, size_t count) {
    auto& map = *local.Shared;
    auto lock = map.AcquireWriteLock();
    uint64_t guest = base + slot * 1024;
    std::vector<uint64_t> pages;
    for (size_t i = 0; i < count; ++i) pages.push_back((guest & ~4095ull) + i * 4096);
    const auto &entry = map.AddBlockMapping(guest, pages, (void*)(guest + 16), lock);
    assert(std::ranges::equal(entry.CodePages, pages));
    for (uint64_t pg : entry.CodePages) {
        map.AddBlockExecutableRange(std::array{guest}, pg, 4096, lock);
        if (local.BcdRecent) local.BcdRecent->Register(local.CachedCodePages, guest, pg >> 12);
        else local.CachedCodePages[pg >> 12].insert(guest);
    }
    local.AddL1Entry(guest, entry.HostCode);
    if (!local.DisableL2Cache()) local.l2[guest % local.VirtualMemSize] = {entry.HostCode, guest};
    for (unsigned i = 0; i < 3; ++i) {
        auto &link = records[3 * slot + i];
        link.id = 3 * slot + i;
        map.AddBlockLink(guest, &link, unlinkGuest, lock);
    }
}

static void compare(bool full, bool folded) {
    Before::BcdFold = After::BcdFold = folded;
    Before::GuestToHostMap a;
    After::GuestToHostMap b;
    Before::Local left(&a, full);
    After::Local right(&b, full);
    std::mt19937_64 random(8829);
    auto drop = [&](uint64_t address, uint64_t length) {
        removed.clear();
        a.InvalidateRange(address, length);
        auto expected = removed;
        removed.clear();
        b.InvalidateRange(address, length);
        assert(expected == removed && a.BlockLinks->size() == b.BlockLinks->size());
        assert(left.InvalidateCacheRange(address, length) == right.InvalidateCacheRange(address, length));
    };
    for (unsigned i = 0; i < 12000; ++i) {
        unsigned slot = random() % 512;
        size_t pages = i % 173 ? 1 + random() % 5 : 129;
        left.Dynamic = right.Dynamic = i & 1;
        left.L1PointerMask = right.L1PointerMask = (8192u << (random() % 5)) - 1;
        install(left, slot, pages);
        install(right, slot, pages);
        if (i % 3) drop(base + random() % 0x100000, 1 + random() % (1u << (random() % 16)));
        if (i % 512) continue;
        assert(a.CodePages == b.CodePages && left.CachedCodePages == right.CachedCodePages);
        assert(a.BlockList.size() == b.BlockList.size());
        for (const auto &[key, value] : a.BlockList) {
            const auto &entry = b.BlockList.at(key);
            assert(value.HostCode == entry.HostCode && std::ranges::equal(value.CodePages, entry.CodePages));
        }
        assert(!memcmp(&left.memo, &right.memo, sizeof(left.memo)));
        assert(!memcmp(&left.alt, &right.alt, sizeof(left.alt)));
        assert(!memcmp(left.l1.data(), right.l1.data(), left.l1.size() * sizeof(left.l1[0])));
        if (full) assert(!memcmp(left.l2.data(), right.l2.data(), left.l2.size() * sizeof(left.l2[0])));
    }
    drop(0, UINT64_MAX);
    assert(a.BlockList.empty() && b.BlockList.empty() && b.BlockLinks->empty() && right.CachedCodePages.empty());
}

// Rearranging this queue changes which flag calculations can be removed.
// In particular a loop may enqueue itself before its old entry is popped.
static void checkWorklist() {
    std::mt19937 random(0xBEE5);
    for (unsigned width : {1u, 2u, 4u, 15u, 16u, 17u, 32u, 33u, 258u}) {
        Graph::BlockWorklist actual;
        std::deque<uint32_t> expected;
        Graph::BlockInfo join {};
        for (uint32_t id = 0; id < width; ++id) {
            expected.push_back(id);
            actual.push_back(id);
            join.Predecessors.push_back(id);
            assert(join.Predecessors.size() == id + 1 && join.Predecessors[id] == id);
        }
        assert(std::equal(expected.begin(), expected.end(), join.Predecessors.begin(), join.Predecessors.end()));
        for (unsigned n = 0; n < 4096; ++n) {
            const auto id = n % 2 ? random() % width : expected.back();
            actual.push_front(id);
            expected.push_front(id);
            assert(actual.size() == expected.size() && actual.back() == expected.back());
            for (size_t i = 0; i < actual.size(); ++i) assert(actual[i] == expected[i]);
            actual.pop_back();
            expected.pop_back();
        }
        while (!expected.empty()) {
            assert(!actual.empty() && actual.back() == expected.back());
            actual.pop_back();
            expected.pop_back();
        }
        assert(actual.empty());
        actual.push_front(42);
        assert(actual.size() == 1 && actual.back() == 42);
        actual.pop_back();
    }
}

template<class Entries = DecoderEntries>
static Entries decoded(const auto& keys) {
    if constexpr (requires (Entries e) { e.Finish(); }) {
        Entries result;
        for (auto it = keys.rbegin(); it != keys.rend(); ++it) {
            result.Add(*it);
            result.Add(*it);
        }
        if (!keys.empty()) result.Add(*keys.rbegin());
        result.Finish();
        assert(std::ranges::equal(result, keys));
        return result;
    } else {
        return Entries(keys.begin(), keys.end());
    }
}

static void checkPageEntries() {
    Before::GuestToHostMap a;
    After::GuestToHostMap b;
    const uint64_t alias = base + (1ull << 32);
    auto append = [](auto& map, uint64_t page, const auto& keys) {
        auto lock = map.AcquireWriteLock();
        return map.AddBlockExecutableRange(keys, page, 4096, lock);
    };

    // Recompile a seven-entry cycle in uneven batches, invalidating
    // just the second page. Include two addresses with equal low bits.
    const fextl::set<uint64_t> batches[] {{base + 64, alias + 64}, {base + 7}, {base + 1, base + 2, base + 3, base + 4}};
    for (unsigned i = 0; i < 6144; ++i) {
        const auto& keys = batches[i % 3];
        const auto entries = decoded(keys);
        assert(append(a, base, keys) == (i == 0));
        assert(append(b, base, entries) == (i == 0));
        assert(append(a, base + 4096, keys) && append(b, base + 4096, entries));
        a.InvalidateRange(base + 4096, 1);
        b.InvalidateRange(base + 4096, 1);
    }
#ifdef CHECK_STANDARD
    assert(a.CodePages == b.CodePages);
#else
    assert(b.CodePages.at(base >> 12).capacity() <= 1024);
#endif
    // A partially installed FXCC section may have links without BlockList entries.
    auto drain = [&](auto& map) {
        unsigned id = 0;
        for (const auto& batch : batches) for (auto guest : batch) {
            auto lock = map.AcquireWriteLock();
            auto& link = records[id];
            link.id = id++;
            map.AddBlockLink(guest, &link, unlinkGuest, lock);
        }
        removed.clear();
        map.InvalidateRange(base, 1);
        assert(map.BlockLinks->empty() && map.CodePages.empty() && removed.size() == 7);
        return removed;
    };
    const auto expected = drain(a);
    assert(drain(b) == expected);

    // One recurring last address cannot justify trimming different batches.
    // Disk cache spans and FXCC vectors retain every original registration.
    fextl::vector<uint64_t> file {base + 1, alias + 1};
    for (unsigned i = 0; i < 4096; ++i) {
        const fextl::set<uint64_t> keys {base + i, alias};
        assert(append(a, base, keys) == append(b, base, decoded(keys)));
        assert(append(a, base + 4096, file) == append(b, base + 4096, file));
        auto span = std::span {file};
        assert(append(a, base + 8192, span) == append(b, base + 8192, span));
    }
    assert(a.CodePages == b.CodePages);
}

#ifndef CHECK_STANDARD
static void checkLinks() {
    const auto before = live;
    {
        allocations = largest = 0;
        After::GuestToHostMap map;
        auto lock = map.AcquireWriteLock();
        assert(map.BlockLinks->get_allocator().resource() == &map.BlockLinks_mbr);
        unsigned high = 0;
        for (unsigned pass = 0; pass < 64; ++pass) {
            removed.clear();
            for (unsigned i = 0; i < records.size(); ++i) {
                records[i].id = i;
                map.AddBlockLink(base + i % 2, &records[i], unlinkGuest, lock);
                map.AddBlockLink(base + i % 2, &records[i], [](Link*) { std::abort(); }, lock);
            }
            if (!pass) high = allocations;
            assert(map.BlockLinks->size() == records.size() && allocations == high);
            assert(high > 1 && high < 64 && largest <= 4096);
            map.Erase(base, lock);
            assert(removed.size() == records.size() / 2);
            if (pass % 2) {
                // Reset with both live and recycled nodes. No stale callbacks.
                map.ClearCache(lock);
                assert(removed.size() == records.size() / 2);
            } else {
                map.Erase(base + 1, lock);
                assert(removed.size() == records.size());
            }
            assert(map.BlockLinks->empty() && allocations == high);
        }
    }
    assert(live == before);
}

static void checkOwnership() {
    using Pages = After::GuestToHostMap::BlockPages;
    static_assert(sizeof(After::GuestToHostMap::BlockEntry) <= sizeof(Before::GuestToHostMap::BlockEntry));
    for (unsigned n : {0, 1, 2, 3, 4, 17, 129, 2000}) {
        std::set<uint64_t> source;
        for (unsigned i = 0; i < n; ++i) source.insert(i * 4096);
        auto addresses = decoded(source);
        allocations = 0;
        Pages a(addresses), b(std::move(a)), c;
        c = std::move(b);
        assert(allocations == (n > 2 ? 1u : 0u) && a.size() == 0 && b.size() == 0);
        addresses.clear();
        assert(std::ranges::equal(std::span<const uint64_t>{c}, source));
        source.clear();
        for (unsigned i = 0; i < n; ++i) assert(c[i] == i * 4096);
    }
}

#endif

static void checkScrub() {
    constexpr size_t page = 16384;
    auto *arena = static_cast<unsigned char*>(mmap(nullptr, 5 * page, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0));
    assert(arena != MAP_FAILED);
    assert(!mprotect(arena + page, 3 * page, PROT_READ));
    assert(!Before::ZeroScrub(arena + page, 3 * page) && !After::ZeroScrub(arena + page, 3 * page));
    assert(!mprotect(arena + page, 3 * page, PROT_READ | PROT_WRITE));
    std::mt19937 rng(1804);
    auto *end = arena + 4 * page;
    for (size_t i = 0; i < 12000; ++i) {
        const size_t n = i < 513 ? i : rng() % (3 * page - 1);
        auto *p = end - n;
        p[-1] = 0x5a;
        memset(p, 0, n);
        size_t stale = 0;
        for (size_t j = 0; j < n; j += page) {
            if (rng() % 4 == 0) continue;
            size_t len = std::min(page, n - j);
            p[j + (i % 2 ? len - 1 : rng() % len)] = 0x80;
            stale += len;
        }
        assert(After::ZeroScrub(p, n) == stale && p[-1] == 0x5a);
        assert(std::all_of(p, end, [](unsigned char byte) { return !byte; }));
    }
    assert(!munmap(arena, 5 * page));
}

int main() {
    checkWorklist();
    checkPageEntries();
#ifndef CHECK_STANDARD
    checkLinks();
    checkOwnership();
#endif
    for (auto full : {false, true}) for (auto folded : {false, true}) compare(full, folded);
    checkScrub();
    assert(!live);
    puts("PASS FEX flag worklist, block pages, 48,000 cache operations and 12,000 protected scan cases");
}
