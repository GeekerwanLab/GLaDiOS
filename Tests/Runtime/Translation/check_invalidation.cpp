// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// One guest instruction crosses a 4 KiB boundary. Change a byte in its
// immediate, invalidate that byte and check every FEX thread's view.
#include "Interface/Core/CPUBackend.h"
#include "Interface/Core/Frontend.h"
#include "Interface/Core/LookupCache.h"
#include <FEXCore/Core/SignalDelegator.h>
#include <FEXCore/Debug/InternalThreadState.h>
#include <FEXCore/HLE/SyscallHandler.h>
#include <FEXCore/HLE/SourcecodeResolver.h>
#include <fcntl.h>
#include <FEXCore/Utils/AllocatorHooks.h>
#include <algorithm>
#include <array>
#include <csetjmp>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mutex>
#include <numeric>
#include <pthread/qos.h>
#include <random>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <vector>

using namespace FEXCore;
using namespace FEXCore::X86State;
using Thread = Core::InternalThreadState;
constexpr unsigned groups = 2048, stride = 16384, offsets[] = {16, 4094, 0x1100, 0x2100};
alignas(16384) static uint8_t guest[groups * stride], stack[1 << 18];
static std::vector<std::pair<void*, size_t>> executable;
static jmp_buf finish;
static unsigned result, removed;

[[noreturn]] static void fail(const char* why) {
    std::fprintf(stderr, "%s\n", why);
    std::exit(2);
}
#define CHECK(test) do { if (!(test)) fail(#test); } while (0)

extern "C" void __clear_cache(void* start, void* end) {
    sys_icache_invalidate(start, static_cast<char*>(end) - static_cast<char*>(start));
}

static void* mapMemory(void* hint, size_t size, int prot, int flags, int fd, off_t offset) {
    void* ptr = mmap(hint, size, prot & ~PROT_EXEC, flags, fd, offset);
    CHECK(ptr != MAP_FAILED);
    if (prot & PROT_EXEC) executable.emplace_back(ptr, size);
    return ptr;
}

static uint64_t address(unsigned i, unsigned j) {
    return reinterpret_cast<uint64_t>(guest + i * stride + offsets[j]);
}

struct Handler final : HLE::SyscallHandler {
    size_t length = sizeof guest;
    void HandleSyscall(Core::CpuStateFrame* frame) override {
        CHECK(frame->State.gregs[REG_RAX] == 60);
        std::longjmp(finish, 1);
    }
    HLE::ExecutableRangeInfo QueryGuestExecutableRange(Thread*, uint64_t pc) override {
        const auto base = reinterpret_cast<uint64_t>(guest);
        if (pc - base >= length) return {};
        return {base, length, false};
    }
    std::optional<ExecutableFileSectionInfo> LookupExecutableFileSection(Thread*, uint64_t) override {
        return std::nullopt;
    }
};

// Earlier builds exposed a map directly. Test the new emitter's ordered
// table with nonmonotonic guest PCs sharing the same low 32 bits.
template<class Code>
static void checkCompiledEntries(Code code) {
    if constexpr (requires { code.FindEntry(0); }) {
        uint8_t host[65] {};
        CHECK(!code.FindEntry(0));
        for (uint64_t i = 64; i; --i) code.AddEntry(i << 32, host + i);
        CHECK(code.EntryPoints.size() == 64);
        for (uint64_t i = 1; i <= 64; ++i) {
            const auto pc = i << 32;
            code.AddEntry(pc, host);
            CHECK(code.EntryPoints[i - 1].first == pc && code.FindEntry(pc) == host + i);
            CHECK(!code.FindEntry(pc + 1));
        }
        CHECK(!code.FindEntry(0) && code.EntryPoints.size() == 64);
    }
}

static void checkDecoder(Thread* thread, Handler& sys) {
    checkCompiledEntries(CPU::CPUBackend::CompiledCode {});
    using Status = Frontend::Decoder::DecodedBlockStatus;
    auto& d = *thread->FrontendDecoder;
    constexpr size_t start = 4093;
    auto* p = guest + start;
    auto pc = reinterpret_cast<uint64_t>(p);
    // NOP, JNE back to the entry, MOV EAX,imm32, RET.
    const uint8_t code[] = {0x90, 0x75, 0xfd, 0xb8, 1, 2, 3, 4, 0xc3};
    std::memcpy(p, code, sizeof code);
    auto decode = [&](size_t pause = 0) {
        d.SetupDecodeInstructionsAtEntry(thread, pc, 16);
        CHECK(!d.AllocFailed());
        if (pause) {
            d.DecodeLoop(p, pause);
            const auto* partial = d.GetDecodedBlockInfo();
            CHECK(!partial->Blocks.empty() && !partial->TotalInstructionCount);
            CHECK(std::ranges::is_sorted(partial->EntryPoints) && std::ranges::is_sorted(partial->CodePages));
        }
        d.DecodeLoop(p);
        auto* info = d.GetDecodedBlockInfo();
        CHECK(!info->Blocks.empty() && info->Blocks[0].Entry == pc);
        d.DelayedDisownBuffer();
        return info;
    };
    auto* info = decode(1);
    CHECK(info->Blocks.size() == 2 && info->TotalInstructionCount == 4 && info->CodePages.size() == 2);
    CHECK(info->EntryPoints.size() == 1 && info->EntryPoints.contains(pc));
    // Every JNE has the same target. The final one also falls through
    // to that target. Pausing after the first JNE leaves two pending PCs.
    const uint8_t join[] = {0x75, 4, 0x75, 2, 0x75, 0, 0xc3};
    std::memcpy(p, join, sizeof join);
    for (unsigned pause : {0u, 1u}) {
        const auto* joined = decode(pause);
        CHECK(joined->Blocks.size() == 4 && joined->TotalInstructionCount == 4);
        for (size_t i = 0; i < 4; ++i) CHECK(joined->Blocks[i].Entry == pc + 2*i);
    }

    // A new backward edge splits a retained block at the second NOP.
    const uint8_t split[] = {0x90, 0x90, 0x75, 0xfd, 0xc3};
    std::memcpy(p, split, sizeof split);
    const auto* cut = decode(1);
    CHECK(cut->Blocks.size() == 3 && cut->TotalInstructionCount == 4);
    CHECK(cut->Blocks[1].Entry == pc + 1 && cut->Blocks[1].NumInstructions == 2);

    // Both conditions jump into the immediate, not an instruction boundary.
    const uint8_t omitted[] = {0xb8, 1, 2, 3, 4, 0x74, 0xfa, 0x75, 0xf8, 0xc3};
    std::memcpy(p, omitted, sizeof omitted);
    const auto* kept = decode();
    CHECK(kept->Blocks.size() == 3 && kept->TotalInstructionCount == 4);
    CHECK(kept->Blocks[1].Entry == pc + 7 && kept->Blocks[2].Entry == pc + 9);

    // Visit the upper CALL first, then jump back into a gap. The second
    // CALL revisits a page and adds a lower return PC just before pausing.
    auto branch = [&](int at, uint8_t opcode, int target) {
        const int32_t delta = target - (at + 5);
        p[at] = opcode;
        std::memcpy(p + at + 1, &delta, sizeof delta);
    };
    branch(0, 0xe9, 8192);
    branch(8192, 0xe8, 0);
    branch(8197, 0xe9, 16);
    branch(16, 0xe8, 0);
    p[21] = 0xc3;
    for (unsigned pause : {0u, 20u}) {
        const auto* calls = decode(pause);
        const auto page = pc - start;
        const std::array entries {pc, pc + 21, pc + 8197};
        CHECK(calls->Blocks.size() == 5 && calls->TotalInstructionCount == 5);
        CHECK(std::ranges::equal(calls->CodePages, std::array {page, page + 4096, page + 8192, page + 12288}));
        CHECK(std::ranges::equal(calls->EntryPoints, entries));
        for (const auto& block : calls->Blocks)
            CHECK(block.IsEntryPoint == std::ranges::binary_search(entries, block.Entry));
    }
    // Skipping the lower return block must not hide the higher entry.
    p[21] = p[22] = 0;
    const auto* skipped = decode(20);
    CHECK(skipped->Blocks.size() == 4 && skipped->EntryPoints.contains(pc + 21));
    CHECK(skipped->Blocks.back().Entry == pc + 8197 && skipped->Blocks.back().IsEntryPoint);
    std::memcpy(p, code, sizeof code);
    // A breakpoint must win even with the entire range cached.
    auto& s = thread->CurrentFrame->State;
    s.Dr[0] = pc + 1;
    s.Dr7 = 1;
    CHECK(decode()->Blocks.front().BlockStatus == Status::BREAKPOINT_0);
    // The byte at pc + 1 is now an immediate, fetched through ReadData
    // instead of PeekByte. Keep the same cached range and breakpoint.
    p[0] = 0xb0; // MOV AL,imm8
    p[2] = 0xc3; // RET
    CHECK(decode()->Blocks.front().BlockStatus == Status::BREAKPOINT_0);
    s.Dr7 = 0;
    CHECK(decode()->TotalInstructionCount == 2);
    p[0] = 0xb8;
    sys.length = start + 3;
    d.ResetExecutableRangeCache();
    CHECK(decode()->Blocks.front().BlockStatus == Status::PARTIAL_DECODE_INST);
    sys.length = sizeof guest;
    d.ResetExecutableRangeCache();
    std::memset(p, 0x66, 15);
    p[15] = 0x90;
    CHECK(decode()->Blocks.front().BlockStatus == Status::INVALID_INST);
}

static void run(Context::Context* ctx, Thread* t, unsigned i, unsigned j, bool changed, uint64_t entry = 0) {
    auto& s = t->CurrentFrame->State;
    s.rip = entry ? entry : address(i, j);
    if (entry) s.callret_sp = reinterpret_cast<uintptr_t>(t->CallRetStackBase) + Thread::CALLRET_DEFAULT_OFFSET;
    s.gregs[REG_RSP] = reinterpret_cast<uintptr_t>(stack + sizeof stack - 64);
    s.gregs[REG_RSI] = reinterpret_cast<uintptr_t>(&result);
    result = 0;
    if (!setjmp(finish)) {
        ctx->ExecuteThread(t);
        fail("missing exit syscall");
    }
    CHECK(result == (changed ? 0x34340000 : 0x12340000) + 4 * i + j);
}

static uint64_t now() {
    timespec time {};
    CHECK(!clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time));
    return time.tv_sec * 1000000000ull + time.tv_nsec;
}

// Exercise the existing FXCC wire format. These are synthetic page
// records, not instructions. No file-backed code is ever executed.
static void checkFile(Context::Context* ctx, Thread* thread, const char* action, const char* filename) {
    const bool write = !std::strcmp(action, "write");
    const bool partial = !std::strcmp(action, "partial");
    const bool reject = !std::strcmp(action, "reject");
    CHECK(write || partial || reject || !std::strcmp(action, "read"));
    const uint64_t base = write ? 0x140000000ULL : 0x7311100000ULL;
    const unsigned first = partial ? 333 : 0, last = partial ? 1663 : groups;
    const auto pages = [&](unsigned i) {
        constexpr unsigned counts[] = {0, 1, 2, 3, 5, 9, 15, 129};
        std::vector<uint64_t> out;
        for (unsigned j = 0; j < counts[i % 8]; ++j)
            out.push_back(base + i * 65536 + j * 4096);
        return out;
    };
    ExecutableFileInfo info {};
    info.FileId = 98123;
    info.Filename = "synthetic.exe";
    info.MappedSize = (groups + 10) * 65536;
    ExecutableFileSectionInfo section {info, base, base + first * 65536, base + last * 65536};
    auto& cache = ctx->GetCodeCache();
    auto& table = *thread->LookupCache->Shared;
    if (write) {
        cache.InitiateCacheGeneration();
        auto buffer = static_cast<Context::ContextImpl*>(ctx)->GetLatest();
        auto block = buffer->AtomicAllocateBuffer(groups * 16);
        CHECK(block.BufferAllocationOffset && block.BufferBase == block.BufferAllocationOffset);
        std::memset(block.BufferAllocationOffset, 0x5a, groups * 16);
        {
            auto lock = table.AcquireWriteLock();
            for (unsigned i = 0; i < groups; ++i) {
                auto pc = base + i * 65536 + 128;
                auto values = pages(i);
                table.AddBlockMapping(pc, values, block.BufferAllocationOffset + 16 * i, lock);
                for (auto pg : values) table.AddBlockExecutableRange(std::array{pc}, pg, 4096, lock);
            }
        }
        int fd = open(filename, O_RDWR | O_CREAT | O_EXCL, 0600);
        CHECK(fd >= 0 && cache.SaveData(*thread, fd, section, 0) && !close(fd));
        return;
    }
    int fd = open(filename, O_RDONLY);
    CHECK(fd >= 0);
    auto n = lseek(fd, 0, SEEK_END);
    CHECK(n > 0);
    auto* data = static_cast<std::byte*>(mmap(nullptr, n, PROT_READ, MAP_PRIVATE, fd, 0));
    CHECK(data != MAP_FAILED && !close(fd));
    auto mapped = cache.LoadCache({data, size_t(n)}, info, base);
    if (reject) {
        CHECK(!mapped && table.BlockList.empty() && !munmap(data, n));
        return;
    }
    CHECK(mapped && mapped->NumBlocks == groups);
    cache.RegisterMappedCodeBuffer(*mapped);
    CHECK(cache.EnableLoadedSection(thread, *mapped, section) && table.BlockList.size() == last - first);
    // Make any accidental reference to the staging data fault.
    CHECK(!mprotect(data, n, PROT_NONE));
    for (unsigned i = first; i < last; ++i) {
        auto pc = base + i * 65536 + 128;
        const auto& entry = table.BlockList.at(pc);
        CHECK(entry.HostCode == uintptr_t(mapped->CodeBuffer.data()) + i * 16);
        CHECK(std::ranges::equal(pages(i), entry.CodePages));
        for (auto pg : entry.CodePages) {
            const auto& refs = table.CodePages.at(pg >> 12);
            CHECK(std::find(refs.begin(), refs.end(), pc) != refs.end());
        }
    }
    CHECK(!mprotect(data, n, PROT_READ));
    mapped.reset();
    CHECK(!munmap(data, n));
}

int main(int argc, char** argv) {
    const bool relink = argc == 4 && !std::strcmp(argv[1], "links");
    CHECK(argc == 2 || argc == 3 || relink);
    const bool metadata = argc == 3;
    const bool decoder = argc == 2 && !std::strcmp(argv[1], "decoder");
    const unsigned owners = metadata || decoder ? 1 : std::atoi(argv[relink ? 2 : 1]);
    CHECK(owners == 1 || owners == 6);
    (void)pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
    std::memset(guest, 0xcc, sizeof guest);
    for (unsigned i = 0; i < groups; ++i) for (unsigned j = 0; j < 4; ++j) {
        // mov eax, imm32 / mov [rsi], eax / mov eax, 60 / syscall / ud2
        uint8_t body[] = {0xb8,0,0,0,0,0x89,0x06,0xb8,60,0,0,0,0x0f,0x05,0x0f,0x0b};
        uint32_t v = 0x12340000 + 4 * i + j;
        std::memcpy(body + 1, &v, sizeof v);
        std::memcpy(reinterpret_cast<void*>(address(i, j)), body, sizeof body);
    }

    Handler sys;
    SignalDelegator sig;
    Allocator::mmap = mapMemory;
    LogMan::Throw::InstallHandler(fail);
    setenv("MADEIRA_FEX_CB_SAMPLE", "0", 1);
    Config::Initialize();
    Config::Set(Config::CONFIG_IS64BIT_MODE, "1");
    if (metadata) {
        Config::Set(Config::CONFIG_ENABLECODECACHINGWIP, "1");
        Config::Set(Config::CONFIG_ENABLELAZYCODECACHINGWIP, "1");
    }
    if (relink) Config::Set(Config::CONFIG_MULTIBLOCK, "0");
    Config::Set(Config::CONFIG_DISABLEL2CACHE, "1");
    Config::Set(Config::CONFIG_DYNAMICL1CACHE, "0");
    HostFeatures host {};
    host.ProcessFeatures.HostType = HostFeatures::HostTypeEnum::Linux;
    host.ProcessFeatures.Is64BitMode = true;
    host.DCacheLineLog2 = 4;
    host.CPUMIDRs.resize(8);
    auto ctx = Context::Context::CreateNewContext(host);
    ctx->SetSignalDelegator(&sig);
    ctx->SetSyscallHandler(&sys);
    ctx->SetHardwareTSOSupport(false);
    CHECK(ctx->InitCore());

    if (metadata) {
        auto* thread = ctx->CreateThread();
        CHECK(thread);
        checkFile(ctx.get(), thread, argv[1], argv[2]);
        ctx->DestroyThread(thread);
        ctx.reset();
        Config::Shutdown();
        return 0;
    }
    std::vector<Thread*> threads;
    Core::CPUState::gdt_segment segment {};
    segment.L = segment.P = segment.S = 1;
    segment.Type = 11;
    for (unsigned k = 0; k < owners; ++k) {
        auto* t = ctx->CreateThread();
        CHECK(t);
        threads.push_back(t);
        auto& s = t->CurrentFrame->State;
        s.cs_idx = 0;
        s.segment_arrays[0] = &segment;
        auto* p = mmap(nullptr, Thread::CALLRET_STACK_SIZE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        CHECK(p != MAP_FAILED);
        t->CallRetStackBase = p;
        s.callret_sp = reinterpret_cast<uintptr_t>(p) + Thread::CALLRET_DEFAULT_OFFSET;
    }

    auto* t = threads.front();
    auto* map = t->LookupCache->Shared;
    auto buffer = static_cast<Context::ContextImpl*>(ctx.get())->GetLatest();
    auto protect = [&](int access) {
        for (auto [p, size] : executable) {
            // Leave the host page containing FEX's final guard untouched.
            if (p == buffer->GetBufferBase()) {
                CHECK(size >= size_t(getpagesize()) && buffer->AllocatedSpaceUsed() <= size - getpagesize());
                size -= getpagesize();
                CHECK(!mprotect(static_cast<uint8_t*>(p) + size, getpagesize(), PROT_NONE));
            }
            CHECK(!mprotect(p, size, PROT_READ | access));
        }
    };
    auto drop = [&](uint64_t start, uint64_t length) {
        std::scoped_lock lock(ctx->GetCodeInvalidationMutex());
        ctx->InvalidateCodeBuffersCodeRange(start, length);
        for (auto* thread : threads) ctx->InvalidateThreadCachedCodeRange(thread, start, length);
    };
    auto cleanup = [&]() {
        for (auto* thread : threads) {
            auto* shadow = thread->CallRetStackBase;
            ctx->DestroyThread(thread);
            CHECK(!munmap(shadow, Thread::CALLRET_STACK_SIZE));
        }
        buffer.reset();
        ctx.reset();
        Config::Shutdown();
    };
    if (decoder) {
        checkDecoder(t, sys);
        cleanup();
        return 0;
    }
    if (relink) {
        // Compile 512 guest CALLs and 512 JMPs in separate blocks to
        // the same cross-page target. Find their real linker records.
        constexpr unsigned count = 1024;
        using Record = Context::ExitFunctionLinkData;
        using Linker = uint64_t (*)(Core::CpuStateFrame*, Record*);
        std::array<Record*, count> records {};
        std::array<uint32_t*, count> sites {};
        std::array<uint32_t, count> original {};
        const auto pc = address(0, 1);
        auto readFootprint = []() -> int64_t {
            task_vm_info_data_t info {};
            mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
            CHECK(task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &n) == KERN_SUCCESS);
            return info.phys_footprint;
        };
        const auto initial = readFootprint();
        auto high = initial;
        std::array<unsigned, count> order {};
        std::iota(order.begin(), order.end(), 0);
        std::shuffle(order.begin(), order.end(), std::mt19937(18409));
        for (unsigned i : order) {
            auto* src = reinterpret_cast<uint8_t*>(address(i + 1, 0));
            src[0] = i % 2 ? 0xe8 : 0xe9;
            int32_t delta = (guest + offsets[1]) - (src + 5);
            std::memcpy(src + 1, &delta, 4);
            size_t begin = buffer->AllocatedSpaceUsed();
            ctx->CompileRIP(t, address(i + 1, 0));
            for (size_t off = begin + 16; off + sizeof(Record) <= buffer->AllocatedSpaceUsed(); off += 8) {
                auto* data = buffer->GetBufferBase() + off;
                Record candidate {};
                std::memcpy(&candidate, data, sizeof candidate);
                if (candidate.GuestRIP != pc || *reinterpret_cast<uint32_t*>(data - 16) != 0x14000002u) continue;
                auto delta = candidate.CallerOffset;
                CHECK(!records[i] && delta < 0 && delta % 4 == 0 && delta >= -int64_t(off - begin - 16));
                records[i] = reinterpret_cast<Record*>(data);
                sites[i] = reinterpret_cast<uint32_t*>(data - 16 + delta);
                original[i] = *sites[i];
                CHECK(original[i] == ((i % 2 ? 0x94000000u : 0x14000000u) | uint32_t(-delta / 4)));
            }
            CHECK(records[i]);
        }
        uint64_t linking = 0, unlinking = 0;
        const unsigned loops = std::atoi(argv[3]);
        CHECK(loops && loops <= 4096);
        for (unsigned round = 0; round < loops; ++round) {
            guest[offsets[1] + 4] = round % 2 ? 0x34 : 0x12;
            ctx->CompileRIP(t, pc);
            uint64_t host = map->BlockList.at(pc).HostCode;
            auto start = now();
            for (unsigned i : order) {
                // Patch during RW, then execute during RX.
                auto* frame = threads[i % owners]->CurrentFrame;
                auto link = reinterpret_cast<Linker>(frame->Pointers.ExitFunctionLink);
                CHECK(link(frame, records[i]) == host);
                CHECK(*sites[i] == (0x14000000u | (((host - uintptr_t(sites[i])) >> 2) & 0x03ffffffu)));
            }
            linking += now() - start;
            CHECK(map->BlockLinks->size() == count && map->BlockList.size() == count + 1);
            protect(PROT_EXEC);
            unsigned n = round == 0 || round + 1 == loops ? count : owners;
            for (unsigned k = 0; k < n; ++k)
                run(ctx.get(), threads[k % owners], 0, 1, round % 2, address(order[(7 * round + k) % count] + 1, 0));
            protect(PROT_WRITE);
            high = std::max(high, readFootprint());
            start = now();
            drop(pc + 4, 1);
            unlinking += now() - start;
            CHECK(map->BlockLinks->empty() && map->BlockList.size() == count);
            // With no known return target the linker changes BL to B.
            for (unsigned i : order) CHECK(*sites[i] == (original[i] & 0x7fffffffu));
        }
        auto weak = std::weak_ptr<CPU::CodeBuffer>(buffer);
        auto bytes = buffer->AllocatedSpaceUsed();
        cleanup();
        CHECK(weak.expired());
        std::printf("%.2f %.2f %lld %lld %zu\n", linking / double(loops * count), unlinking / double(loops * count),
                    high - initial, readFootprint() - initial, bytes);
        return 0;
    }
    auto hit = [](Thread* thread, uint64_t pc) { return thread->LookupCache->FindBlock(thread, pc) != 0; };
    std::vector<Context::ExitFunctionLinkData> links(groups * 8);
    std::vector<unsigned> order(groups);
    std::iota(order.begin(), order.end(), 0);
    std::shuffle(order.begin(), order.end(), std::mt19937(18409));

    auto start = now();
    for (unsigned i = 0; i < groups; ++i)
        for (unsigned j = 0; j < 4; ++j) ctx->CompileRIP(t, address(i, j));
    auto cold = now() - start;
    CHECK(t->LookupCache->Shared == map);
    for (unsigned i = 0; i < groups; ++i) for (unsigned j = 0; j < 4; ++j) {
        const auto pc = address(i, j);
        CHECK(map->BlockList.at(pc).CodePages.size() == (j == 1 ? 2 : 1));
        for (auto* thread : threads) CHECK(hit(thread, pc));
        auto lock = map->AcquireWriteLock();
        for (unsigned k = 0; k < 2; ++k) {
            auto* link = &links[8 * i + 2 * j + k];
            link->HostCode = 1;
            map->AddBlockLink(pc, link, [](auto* record) {
                CHECK(record->HostCode);
                record->HostCode = 0;
                ++removed;
            }, lock);
        }
    }

    protect(PROT_EXEC);
    for (unsigned j = 0; j < 4; ++j) for (auto* thread : threads) run(ctx.get(), thread, 0, j, false);
    protect(PROT_WRITE);
    start = now();
    for (int r = 0; r < 8; ++r) for (auto i : order) drop(reinterpret_cast<uint64_t>(guest + i * stride + 3 * 4096), 4096);
    auto empty = now() - start;
    CHECK(!removed);

    for (auto i : order) guest[i * stride + offsets[1] + 4] = 0x34;
    start = now();
    for (auto i : order) drop(address(i, 1) + 4, 1);
    auto invalidate = now() - start;
    CHECK(removed == 4 * groups);
    for (auto i : order) for (unsigned j = 0; j < 4; ++j) {
        const bool retained = j == 0 || j == 3;
        for (auto* thread : threads) CHECK(hit(thread, address(i, j)) == retained);
        for (unsigned k = 0; k < 2; ++k) CHECK(bool(links[8 * i + 2 * j + k].HostCode) == retained);
    }

    start = now();
    for (auto i : order) for (unsigned j : {1, 2}) ctx->CompileRIP(t, address(i, j));
    auto warm = now() - start;
    for (auto* thread : threads) for (auto i : order)
        for (unsigned j = 0; j < 4; ++j) CHECK(hit(thread, address(i, j)));
    protect(PROT_EXEC);
    for (unsigned i = 0; i < groups; ++i)
        for (unsigned j = 0; j < 4; ++j) run(ctx.get(), threads[i % owners], i, j, j == 1);
    protect(PROT_WRITE);
    drop(reinterpret_cast<uint64_t>(guest), sizeof guest);
    CHECK(removed == 8 * groups && map->BlockList.empty());
    for (auto* thread : threads) for (auto i : order)
        for (unsigned j = 0; j < 4; ++j) CHECK(!hit(thread, address(i, j)));

    std::printf("%.2f %.2f %.2f %.2f\n", cold / (4. * groups), empty / (8. * groups),
                invalidate / double(groups), warm / (2. * groups));
    cleanup();
}
