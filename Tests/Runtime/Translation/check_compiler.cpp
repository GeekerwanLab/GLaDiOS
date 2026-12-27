// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
// Translate verified x86 code sections as read-only data on Apple silicon.
// Neither the guest code nor the generated instructions are executed.
#include "Interface/Core/CPUBackend.h"
#include "Interface/Core/Dispatcher/Dispatcher.h"
#include "Interface/Context/Context.h"
#include "Interface/Core/LookupCache.h"
#include "Interface/Core/Frontend.h"
#include <FEXCore/Core/SignalDelegator.h>
#include <FEXCore/Debug/InternalThreadState.h>
#include <FEXCore/HLE/SyscallHandler.h>
#include <FEXCore/Utils/Allocator.h>
#include <FEXCore/Utils/AllocatorHooks.h>
#include <FEXCore/Utils/LogManager.h>
#include <algorithm>
#include <cstdlib>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <libkern/OSCacheControl.h>
#include <pthread/qos.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <random>
#include <string>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <time.h>
#include <vector>

using namespace FEXCore;
using Thread = Core::InternalThreadState;

[[noreturn]] static void fail(const char* why) {
    std::fprintf(stderr, "compile-only check: %s\n", why);
    std::exit(2);
}
#define CHECK(C)                                                                                                   \
    do {                                                                                                           \
        if (!(C)) fail(#C);                                                                                        \
    } while (0)

extern "C" void __clear_cache(void* p, void* e) {
    sys_icache_invalidate(p, static_cast<char*>(e) - static_cast<char*>(p));
}

static void* noexec(void* hint, size_t len, int prot, int flags, int fd, off_t offset) {
    auto* ptr = mmap(hint, len, prot & ~PROT_EXEC, flags, fd, offset);
    CHECK(ptr != MAP_FAILED);
    return ptr;
}

static bool feature(const char* k) {
    int v = 0;
    size_t n = sizeof(v);
    return sysctlbyname(k, &v, &n, nullptr, 0) == 0 && v == 1;
}

constexpr size_t slot = 4u << 20, maxFiles = 48;
static uint8_t* guest;
static size_t lengths[maxFiles];
static uint64_t base;

struct Handler final : HLE::SyscallHandler {
    uint32_t lookups{};
    void HandleSyscall(Core::CpuStateFrame*) override { fail("guest execution is disabled"); }
    HLE::ExecutableRangeInfo QueryGuestExecutableRange(Thread*, uint64_t pc) override {
        uint64_t i = (pc - base) / slot;
        if (i >= maxFiles || (pc - base) % slot >= lengths[i]) return {};
        return {base + i * slot, lengths[i], false};
    }
    std::optional<ExecutableFileSectionInfo> LookupExecutableFileSection(Thread*, uint64_t) override {
        ++lookups;
        return std::nullopt;
    }
};

static uint64_t cpuTime() {
    timespec t{};
    CHECK(!clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t));
    return t.tv_sec * 1000000000ULL + t.tv_nsec;
}

static uint32_t read32(FILE* f) {
    uint32_t v;
    CHECK(fread(&v, sizeof(v), 1, f) == 1);
    return v;
}

// Input from check_compiler.py only. Each record contains offsets of unique
// entrypoints in the following .text section. Fixed slots disambiguate files.
static void load(FILE* f, std::vector<uint64_t>& entries) {
    size_t count = read32(f);
    CHECK(count > 0 && count <= maxFiles);
    for (size_t i = 0; i < count; ++i) {
        size_t n = read32(f), len = read32(f);
        CHECK(n > 0 && n < 100000 && len > 0 && len < slot - 4096);
        lengths[i] = len;
        for (size_t j = 0; j < n; ++j) {
            uint32_t offset = read32(f);
            CHECK(offset < len);
            entries.push_back(base + i * slot + offset);
        }
        CHECK(fread(guest + i * slot, 1, len, f) == len);
    }
    CHECK(fgetc(f) == EOF);
    CHECK(std::is_sorted(entries.begin(), entries.end()));
    CHECK(std::adjacent_find(entries.begin(), entries.end()) == entries.end());
}

static void verifyDecoder(Thread* t, const std::vector<uint64_t>& entries) {
    auto& decoder = *t->FrontendDecoder;
    size_t blocks = 0, insns = 0, nonSuccess = 0;
    for (auto addr : entries) {
        decoder.SetupDecodeInstructionsAtEntry(t, addr, 0);
        CHECK(!decoder.AllocFailed());
        decoder.DecodeLoop(guest + (addr - base));
        auto info = decoder.GetDecodedBlockInfo();
        CHECK(!info->Blocks.empty());
        std::printf("e %llu %llu %zu %zu %zu\n", addr - base, info->TotalInstructionCount, info->Blocks.size(),
                    info->EntryPoints.size(), info->CodePages.size());
        for (auto a : info->EntryPoints) std::printf("r %llu\n", a - base);
        for (auto a : info->CodePages) std::printf("p %llu\n", a - base);
        for (const auto& b : info->Blocks) {
            ++blocks;
            if (b.BlockStatus != Frontend::Decoder::DecodedBlockStatus::SUCCESS) ++nonSuccess;
            std::printf("b %llu %llu %llu %d %d %d\n", b.Entry - base, b.Size, b.NumInstructions,
                        int(b.BlockStatus), int(b.IsEntryPoint), int(b.ForceFullSMCDetection));
            for (size_t j = 0; j < b.NumInstructions; ++j) {
                auto& op = b.DecodedInstructions[j];
                std::printf("i %llu %u %u %u %u\n", op.PC - base, op.InstSize, op.OP, op.OPRaw, op.Flags);
                ++insns;
            }
        }
        decoder.DelayedDisownBuffer();
    }
    std::printf("totals %zu %zu %zu %zu\n", entries.size(), blocks, insns, nonSuccess);
}

// The pinned emitter ends each block with an aligned 64-bit reference to
// the per-process exit linker. Normalize only that reference. Preserve all
// other instructions, padding, relocations, guest RIPs and offsets.
static void image(const uint8_t* start, size_t bytes, uint64_t linker, const GuestToHostMap& map) {
    using Backend = CPU::CPUBackend;
    std::vector<uint8_t> copy(start, start + bytes);
    for (size_t i = 0; i < bytes;) {
        Backend::JITCodeHeader header;
        Backend::JITCodeTail tail;
        CHECK(bytes - i >= sizeof(header) + sizeof(linker) + sizeof(tail));
        memcpy(&header, copy.data() + i, sizeof(header));
        size_t offset = header.OffsetToBlockTail;
        CHECK(offset >= sizeof(header) + sizeof(linker) && offset <= bytes - i - sizeof(tail));
        memcpy(&tail, copy.data() + i + offset, sizeof(tail));
        CHECK(tail.Size >= offset + sizeof(tail) && tail.Size <= bytes - i && tail.Size % 16 == 0);
        auto* location = copy.data() + i + offset - sizeof(linker);
        if (memcmp(location, &linker, sizeof(linker))) {
            CHECK(offset >= sizeof(header) + sizeof(linker) + 4);
            location -= 4;
        }
        CHECK(!memcmp(location, &linker, sizeof(linker)));
        memset(location, 0, sizeof(linker));
        i += tail.Size;
    }
    auto word = [](uint64_t v) { CHECK(fwrite(&v, sizeof(v), 1, stdout) == 1); };
    word(bytes);
    CHECK(fwrite(copy.data(), 1, bytes, stdout) == bytes);
    // Include the actual published entry mappings and both directions of
    // page registration. Hash table iteration order is not significant.
    std::vector<uint64_t> addresses;
    for (auto& [address, entry] : map.BlockList) addresses.push_back(address);
    std::sort(addresses.begin(), addresses.end());
    word(addresses.size());
    for (auto address : addresses) {
        const auto& entry = map.BlockList.at(address);
        const auto offset = entry.HostCode - reinterpret_cast<uint64_t>(start);
        CHECK(offset < bytes);
        word(address);
        word(offset);
        word(entry.CodePages.size());
        for (auto page : entry.CodePages) word(page);
    }
    word(map.CodePages.size());
    for (const auto& [page, entries] : map.CodePages) {
        word(page);
        word(entries.size());
        for (auto address : entries) word(address);
    }
}

int main(int argc, char** argv) {
    CHECK(argc == 4);
    CHECK(!strcmp(argv[2], "decode") || !strcmp(argv[2], "image") || !strcmp(argv[2], "compile"));
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
    // Reusing the same logical guest base also fixes address-constant sizes.
    // The allocator must fail on a collision. Do not request overwrite.
    mach_vm_address_t region = 0x200000000000ULL;
    CHECK(mach_vm_allocate(mach_task_self(), &region, slot * maxFiles, VM_FLAGS_FIXED) == KERN_SUCCESS);
    guest = reinterpret_cast<uint8_t*>(region);
    FILE* f = fopen(argv[1], "rb");
    CHECK(f);
#ifdef FEX_GUEST_WINDOW
    base = 0x10000000;
    const auto window = reinterpret_cast<uint64_t>(guest) - base;
#else
    base = reinterpret_cast<uint64_t>(guest);
#endif
    std::vector<uint64_t> entries;
    load(f, entries);
    CHECK(!fclose(f));
    CHECK(!mprotect(guest, slot * maxFiles, PROT_READ));
    unsigned seed = std::strtoul(argv[3], nullptr, 10);
    if (seed) {
        std::mt19937 gen(seed);
        std::shuffle(entries.begin(), entries.end(), gen);
    }
    Handler handler;
    SignalDelegator signals;
    Allocator::mmap = noexec;
    LogMan::Throw::InstallHandler(fail);
    CHECK(!setenv("MADEIRA_FEX_CB_SAMPLE", "0", 1)); // Same diagnostic setting as the paired kernel suite.
    Config::Initialize();
    Config::Set(Config::CONFIG_DISABLEL2CACHE, "1");
    HostFeatures h{};
#ifdef FEX_GUEST_WINDOW
    Config::Set(Config::CONFIG_IS64BIT_MODE, "0");
    Config::Set(Config::CONFIG_GUEST32BASE, std::to_string(window).c_str());
    Config::Set(Config::CONFIG_X87REDUCEDPRECISION, "1");
    Config::Set(Config::CONFIG_STRICTINPROCESSSPLITLOCKS, "1");
    h.ProcessFeatures.HostType = HostFeatures::HostTypeEnum::Wow64;
    h.ProcessFeatures.Is64BitMode = false;
    h.SupportsAFP = feature("hw.optional.arm.FEAT_AFP");
#else
    Config::Set(Config::CONFIG_IS64BIT_MODE, "1");
    h.ProcessFeatures.HostType = HostFeatures::HostTypeEnum::Linux;
    h.ProcessFeatures.Is64BitMode = true;
    h.SupportsTSOImm9 = feature("hw.optional.arm.FEAT_LRCPC2");
    h.SupportsAVXInst = true;
#endif
    h.DCacheLineLog2 = 4;
    h.SupportsAtomics = feature("hw.optional.arm.FEAT_LSE");
    h.SupportsFlagM = feature("hw.optional.arm.FEAT_FlagM");
    h.SupportsFlagM2 = feature("hw.optional.arm.FEAT_FlagM2");
    h.SupportsRCPC = feature("hw.optional.arm.FEAT_LRCPC");
#ifdef CHECK_SCALAR_FOLD
    h.FoldScalarInserts = !h.SupportsAFP;
    h.FoldSIMD = true;
    h.FoldBitfields = true;
    h.FoldLEA = h.ProcessFeatures.Is64BitMode;
#ifndef FEX_GUEST_WINDOW
    h.FoldBranchMoves = true;
    h.FoldSetCC = true;
#endif
#endif
    h.CPUMIDRs.resize(8);
    auto ctx = Context::Context::CreateNewContext(h);
    ctx->SetSignalDelegator(&signals);
    ctx->SetSyscallHandler(&handler);
    CHECK(ctx->InitCore());
    auto* t = ctx->CreateThread();
    CHECK(t);
    auto& state = t->CurrentFrame->State;
    Core::CPUState::gdt_segment segment{};
    segment.L = h.ProcessFeatures.Is64BitMode;
    segment.P = segment.S = 1;
    segment.Type = 11;
    state.cs_idx = 0;
    state.segment_arrays[0] = &segment;
    if (!std::strcmp(argv[2], "decode")) {
        verifyDecoder(t, entries);
    } else {
        auto buffer = static_cast<Context::ContextImpl*>(ctx.get())->GetLatest();
        auto* map = t->LookupCache->Shared;
        auto begin = cpuTime();
        for (auto addr : entries) ctx->CompileRIP(t, addr);
        auto elapsed = cpuTime() - begin;
        CHECK(map == t->LookupCache->Shared &&
              buffer == static_cast<Context::ContextImpl*>(ctx.get())->GetLatest());
        size_t work = map->BlockList.size();
        size_t bytes = buffer->AllocatedSpaceUsed();
        for (auto addr : entries) CHECK(t->LookupCache->FindBlock(t, addr) != 0);
        if (!std::strcmp(argv[2], "image")) {
            auto linker = static_cast<Context::ContextImpl*>(ctx.get())->Dispatcher->GetExitFunctionLinkerAddress();
            image(buffer->GetBufferBase(), bytes, linker, *map);
        } else {
            auto calls = handler.lookups;
            begin = cpuTime();
            for (auto addr : entries) ctx->CompileRIP(t, addr);
            auto second = cpuTime() - begin;
            CHECK(bytes == buffer->AllocatedSpaceUsed() && handler.lookups == calls &&
                  map->BlockList.size() == work);
            std::printf("%llu %llu %zu %zu %zu %u\n", elapsed, second, entries.size(), work, bytes, calls);
        }
    }
    ctx->DestroyThread(t);
    ctx.reset();
    Config::Shutdown();
    CHECK(mach_vm_deallocate(mach_task_self(), region, slot * maxFiles) == KERN_SUCCESS);
}
