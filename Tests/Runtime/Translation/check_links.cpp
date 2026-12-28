// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
// Host-only check. Use inert integer keys, never a guest block or callback.
#include "Interface/Core/CPUBackend.h"
#include "Interface/Context/Context.h"
#include "Interface/Core/LookupCache.h"
#include <FEXCore/Utils/Allocator.h>
#include <FEXCore/Utils/AllocatorHooks.h>
#include <FEXCore/Utils/LogManager.h>
#include <sys/mman.h>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <vector>

using namespace FEXCore;

[[noreturn]] static void fail(const char* why) {
    std::fprintf(stderr, "block link lifetime: %s\n", why);
    std::exit(2);
}
#define CHECK(x) do { if (!(x)) fail(#x); } while (0)

extern "C" void __clear_cache(void*, void*) { fail("unexpected instruction cache operation"); }

struct Region {
    uintptr_t start;
    size_t bytes;
    bool witnessed{};
    bool released{};
};
static std::vector<Region> regions;
static bool closing;

static void* allocate(void* hint, size_t length, int prot, int flags, int fd, off_t offset) {
    CHECK(!closing && length && !(flags & MAP_FIXED) && !(prot & PROT_EXEC));
    auto* ptr = mmap(hint, length, prot, flags, fd, offset);
    CHECK(ptr != MAP_FAILED);
    regions.push_back({reinterpret_cast<uintptr_t>(ptr), length});
    return ptr;
}

static void identify(const void* value, size_t length) {
    const auto p = reinterpret_cast<uintptr_t>(value);
    for (auto& region : regions) {
        if (p >= region.start && p - region.start < region.bytes) {
            CHECK(length <= region.bytes - (p - region.start));
            region.witnessed = true;
            return;
        }
    }
    fail("map or node outside the tracked regions");
}

static int release(void* ptr, size_t length) {
    CHECK(closing);
    for (auto& region : regions) {
        if (region.start == reinterpret_cast<uintptr_t>(ptr)) {
            CHECK(region.witnessed && !region.released && region.bytes == length);
            CHECK(munmap(ptr, length) == 0);
            region.released = true;
            return 0;
        }
    }
    fail("unmatched release");
}

static void exercise(unsigned count) {
    regions.clear();
    closing = false;
    auto first = std::make_shared<GuestToHostMap>();
    auto last = first;
    auto* links = first->BlockLinks;
    identify(links, sizeof(*links));
    for (unsigned i = 0; i < count; ++i) {
        auto [it, inserted] = links->emplace(GuestToHostMap::BlockLinkTag{i, nullptr}, nullptr);
        CHECK(inserted);
        identify(std::addressof(*it), sizeof(*it));
    }
    first.reset();
    CHECK(last->BlockLinks->size() == count);
    CHECK(regions.size() >= (count ? 2u : 1u));
    closing = true;
    last.reset();
    for (const auto& region : regions) CHECK(region.released);
}

int main() {
    LogMan::Throw::InstallHandler(fail);
    Config::Initialize();
    auto savedMap = Allocator::mmap;
    auto savedUnmap = Allocator::munmap;
    Allocator::mmap = allocate;
    Allocator::munmap = release;
    for (unsigned i = 0; i < 8; ++i) {
        exercise(0);
        exercise(256);
    }
    Allocator::mmap = savedMap;
    Allocator::munmap = savedUnmap;
    Config::Shutdown();
    std::puts("PASS empty and populated block link pages released by the last owner");
}
