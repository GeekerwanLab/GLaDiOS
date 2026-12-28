// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Apple silicon host test. Only locally assembled or compiled guest inputs.
#include "Interface/Context/Context.h"
#include "FEXImage.h"
#include <FEXCore/Core/SignalDelegator.h>
#include <FEXCore/Debug/InternalThreadState.h>
#include <FEXCore/HLE/SourcecodeResolver.h>
#include <FEXCore/HLE/SyscallHandler.h>
#include <FEXCore/Utils/Allocator.h>
#include <FEXCore/Utils/AllocatorHooks.h>
#include <FEXCore/Utils/LogManager.h>
#include <FEXCore/Utils/Threads.h>
#include <string>
#include <thread>
#include <algorithm>
#include <chrono>
#include <csetjmp>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <libkern/OSCacheControl.h>
#include <mach/arm/thread_status.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/ucontext.h>
#include <unistd.h>
#include <vector>
#include <scalar_cases.h>

using namespace FEXCore;
using namespace FEXCore::X86State;
using Thread = Core::InternalThreadState;

static jmp_buf finish;
static uint64_t status;
constexpr size_t guestBytes = 1 << 20;
#ifdef FEX_GUEST_WINDOW
alignas(16384) static uint8_t guest[guestBytes];
#else
static uint8_t* guest;
#endif
alignas(16384) static uint8_t stack[1 << 18], output[256][256];
alignas(16384) static uint32_t input[256][32];
static uint8_t* boundary;
static volatile sig_atomic_t retry, ripLoadFault;
extern "C" uint64_t ios_fex_rip_from_hostpc(uint64_t block, uint64_t pc);
static std::vector<std::pair<void*, size_t>> executable;

[[noreturn]] static void fail(const char* why) {
    std::fprintf(stderr, "%s\n", why);
    std::exit(2);
}

extern "C" void __clear_cache(void* start, void* end) {
    sys_icache_invalidate(start, static_cast<char*>(end) - static_cast<char*>(start));
}

// Precompile the entire fixture before switching from write to execute.
static void* mapMemory(void* hint, size_t size, int prot, int flags, int fd, off_t offset) {
    void* p = mmap(hint, size, prot & ~PROT_EXEC, flags, fd, offset);
    if (p == MAP_FAILED) fail("mmap");
    if (prot & PROT_EXEC) executable.emplace_back(p, size);
    return p;
}

static void guardFault(int signal, siginfo_t* info, void* raw) {
    if (info->si_addr != boundary) _exit(128 + signal);
    auto& machine = *static_cast<ucontext_t*>(raw)->uc_mcontext;
    if (retry || ripLoadFault) {
        if (ripLoadFault && machine.__ns.__v[19] != 0x40c00000) _exit(128 + signal);
        // Like the iOS fault bridge, recover the guest RIP from x28 and the host PC.
        auto* frame = reinterpret_cast<const Core::CpuStateFrame*>(machine.__ss.__x[28]);
        const auto pc = arm_thread_state64_get_pc(machine.__ss);
        const uint64_t rip = ios_fex_rip_from_hostpc(frame->State.InlineJITBlockHeader, pc);
        const uint64_t offset = rip - reinterpret_cast<uintptr_t>(guest);
        _exit(write(STDOUT_FILENO, &offset, sizeof offset) == sizeof offset ? 0 : 2);
    }
    // macOS FEXCore maps XMM3 to v19. MOVSS and ADDSS must have produced
    // [6,0,0,0] before the next instruction faults at the protected page.
    if (machine.__ns.__v[19] != 0x40c00000) _exit(128 + signal);
    _exit(write(STDOUT_FILENO, "guard\n", 6) == 6 ? 0 : 2);
}

// Keep the i686 guest at a fixed virtual address. The code, stack and
// buffers live in the test process at their normal, ASLR-selected addresses.
#ifdef FEX_GUEST_WINDOW
static const uintptr_t windowBase = reinterpret_cast<uintptr_t>(guest) - 0x10000000U;
static uint32_t guestAddress(const void* p) {
    const auto value = reinterpret_cast<uintptr_t>(p) - windowBase;
    if (value > UINT32_MAX) fail("outside guest window");
    return value;
}
#else
static uintptr_t guestAddress(const void* p) { return reinterpret_cast<uintptr_t>(p); }
#endif

struct Handler final : HLE::SyscallHandler, CodeMapOpener {
    const uintptr_t base = guestAddress(guest);
    ExecutableFileInfo info {};
    char path[32] = "scalar-map-XXXXXX";
    unsigned lookups = 0;

    int OpenCodeMapFile() override { return mkstemp(path); }
    void HandleSyscall(Core::CpuStateFrame* frame) override {
        asm volatile("mrs %0,fpsr" : "=r"(status));
        if (frame->State.gregs[REG_RAX] != 60) fail("bad exit");
        std::longjmp(finish, 1);
    }
    HLE::ExecutableRangeInfo QueryGuestExecutableRange(Thread*, uint64_t pc) override {
        if (pc - base >= guestBytes) return {};
        return {base, guestBytes, false};
    }
    std::optional<ExecutableFileSectionInfo> LookupExecutableFileSection(Thread*, uint64_t pc) override {
        ++lookups;
        if (pc - base >= guestBytes) return std::nullopt;
        return ExecutableFileSectionInfo {info, base, base, base + guestBytes};
    }
};

// The disk cache schedules writes through a thread callback supplied by
// the embedding runtime. Run those writes on a normal host worker here.
struct DiskWorker final : Threads::Thread {
    std::thread thread;
    DiskWorker(Threads::ThreadFunc fn, void* arg) : thread(fn, arg) {}
    bool joinable() override { return thread.joinable(); }
    bool join(void**) override { thread.join(); return true; }
    bool detach() override { thread.detach(); return true; }
    bool IsSelf() override { return std::this_thread::get_id() == thread.get_id(); }
};

static fextl::unique_ptr<Threads::Thread> worker(Threads::ThreadFunc fn, void* arg, Threads::Flags, const char*) {
    return fextl::make_unique<DiskWorker>(fn, arg);
}

static bool feature(const char* key) {
    int value = 0;
    size_t size = sizeof value;
    return sysctlbyname(key, &value, &size, nullptr, 0) == 0 && value == 1;
}

// The Windows compiler may outline part of a decoder. Resolve the direct
// CALLs in the emitted code before switching the test allocation to RX.
// Ignore the never-executed syscall continuation, even if it is adjacent
// to a helper. Only trusted kernels produced by windows_bc.py reach here.
static void resolveCalls(Context::Context* ctx, Thread* thread, uintptr_t base, size_t textSize) {
    using Record = Context::ExitFunctionLinkData;
    using Linker = uint64_t (*)(Core::CpuStateFrame*, Record*);
    auto* frame = thread->CurrentFrame;
    auto link = reinterpret_cast<Linker>(frame->Pointers.ExitFunctionLink);
    auto buffer = static_cast<Context::ContextImpl*>(ctx)->GetLatest();
    for (size_t i = 16; i + sizeof(Record) <= buffer->AllocatedSpaceUsed(); i += 8) {
        auto* data = buffer->GetBufferBase() + i;
        Record record {};
        std::memcpy(&record, data, sizeof(record));
        if (record.GuestRIP - base >= textSize) continue;
        uint32_t branch;
        std::memcpy(&branch, data - 16, 4);
        if (branch != 0x14000002u) continue;
        const int64_t delta = record.CallerOffset;
        if (delta >= 0 || delta % 4 || delta < -int64_t(i - 16)) fail("link offset");
        std::memcpy(&branch, data - 16 + delta, 4);
        if ((branch >> 26) != (0x94000000u >> 26)) continue;
        if (branch != (0x94000000u | uint32_t(-delta / 4))) fail("unexpected call site");
        if (!link(frame, reinterpret_cast<Record*>(data))) fail("unresolved call");
    }
}

static void execute(Context::Context* ctx, Thread* thread) {
    if (setjmp(finish) == 0) {
        asm volatile("msr fpsr, xzr" ::: "memory");
        ctx->ExecuteThread(thread);
        fail("no exit");
    }
}

template<typename Real>
static void measure(Context::Context* ctx, Thread* thread, const Guest& kernel) {
    using Clock = std::chrono::steady_clock;
    alignas(64) static Real source[16384], result[16384];
    const bool windows = kernel.textSize != 0;
    if (windows) {
        if (sizeof(Real) != 4 || kernel.textSize > kernel.size) fail("bad Windows input");
        uint32_t x = 0xd74d2ace;
        for (auto& value : source) {
            x ^= x << 13; x ^= x >> 17; x ^= x << 5;
            std::memcpy(&value, &x, 4);
        }
    } else {
        for (int i = 0; i < 16384; ++i) source[i] = (i * 14971 % 65536 - 32768) / Real(32768);
    }
    const size_t Pitch = windows ? 16384 : kernel.size > 512 ? 2048 : 512;
    const size_t Copies = windows ? 1 : guestBytes / Pitch;
    if (kernel.size > Pitch) fail("kernel exceeds slot");
    for (size_t i = 0; i < Copies; ++i) std::memcpy(guest + Pitch * i, kernel.bytes, kernel.size);
    const uintptr_t base = guestAddress(guest);
    const auto start = Clock::now();
    for (size_t i = 0; i < Copies; ++i) ctx->CompileRIP(thread, base + i * Pitch);
    const auto cold = std::chrono::duration<double, std::nano>(Clock::now() - start).count() / Copies;
    for (size_t i = 0; i < Copies; ++i)
        if (!thread->LookupCache->FindBlock(thread, base + i * Pitch)) fail("missing compiled block");
    if (windows) resolveCalls(ctx, thread, base, kernel.textSize);
    const auto bytes = static_cast<Context::ContextImpl*>(ctx)->GetLatest()->AllocatedSpaceUsed();
    for (auto [p, n] : executable) if (mprotect(p, n, PROT_READ | PROT_EXEC)) fail("protect");
    double samples[5] {};
    for (int i = -1; i < 5; ++i) {
        auto& s = thread->CurrentFrame->State;
        s.rip = base;
#ifdef FEX_GUEST_WINDOW
        // i686 cdecl, including a dummy return address and two uint64_t values.
        const uint32_t args[] = {0, guestAddress(source), guestAddress(result), 0x85a308d3u, 0x243f6a88u, Iterations, 0};
        auto* sp = stack + sizeof stack - 68;
        std::memcpy(sp, args, sizeof(args));
        s.gregs[REG_RSP] = guestAddress(sp);
#else
        s.gregs[REG_RSP] = reinterpret_cast<uintptr_t>(stack + sizeof stack - 72);
        if (windows) {
            // Microsoft x64 argument registers and 32 bytes of home space.
            s.gregs[REG_RCX] = reinterpret_cast<uintptr_t>(source);
            s.gregs[REG_RDX] = reinterpret_cast<uintptr_t>(result);
            s.gregs[REG_R8] = 0x243f6a8885a308d3ULL;
            s.gregs[REG_R9] = Iterations;
        } else {
            s.gregs[REG_RDI] = reinterpret_cast<uintptr_t>(source);
            s.gregs[REG_RSI] = reinterpret_cast<uintptr_t>(result);
            s.gregs[REG_RDX] = 0x243f6a8885a308d3ULL;
            s.gregs[REG_RCX] = Iterations;
        }
#endif
        const auto begin = Clock::now();
        execute(ctx, thread);
        const auto ns = std::chrono::duration<double, std::nano>(Clock::now() - begin).count();
        if (i >= 0) samples[i] = ns / Iterations;
    }
    std::printf("%.3f %zu %llu", cold, bytes / Copies, status);
    for (auto ns : samples) std::printf(" %.6f", ns);
    std::putchar('\n');
    std::fwrite(result, 1, sizeof result, stdout);
}

int main(int argc, char** argv) {
    if (argc != 3 && argc != 4) fail("case and mode required");
    const char* probe = argc == 4 ? argv[3] : nullptr;
    auto it = std::find_if(std::begin(cases), std::end(cases), [&](const auto& c) { return !strcmp(c.name, argv[1]); });
    if (it == std::end(cases) || it->size >= guestBytes) fail("unknown case");
    const bool timed = !strcmp(argv[2], "benchmark");
    if (timed != (it->width != 0)) fail("wrong mode for fixture");
    retry = !strcmp(it->name, "retry");
    ripLoadFault = !strcmp(it->name, "rip-guard");
    const bool fault = retry || ripLoadFault || !strcmp(it->name, "guard");
    const bool disk = !strcmp(argv[2], "disk");
    const bool record = !strcmp(argv[2], "map");
    if (probe && (timed || fault || disk)) fail("invalid isolated fixture");
    const bool single = !strncmp(it->name, "hit-", 4);
    if (single && (!probe || strcmp(argv[2], "noafp"))) fail("invalid single-option request");
#ifndef FEX_GUEST_WINDOW
    // SMC checks materialize the guest PC in the emitted code. Different
    // ASLR slides can change its instruction count even for identical builds.
    // Reserve a fixed address without displacing any existing mapping.
    mach_vm_address_t region = 0x200000000000ULL;
    if (mach_vm_allocate(mach_task_self(), &region, guestBytes, VM_FLAGS_FIXED) != KERN_SUCCESS)
        fail("unavailable test address");
    guest = reinterpret_cast<uint8_t*>(region);
#endif
    std::memcpy(guest, it->bytes, it->size);
    std::memset(output, 0xa5, sizeof output);
    // Include both NaN classes, infinities, subnormal and signed zero.
    constexpr uint64_t edges[] = {0, 1, 0x80000000, 0x8000000000000000, 0x7f800000, 0xff800000,
                                  0x7ff0000000000000, 0xfff0000000000000, 0x7ff000017f800001,
                                  0x7ff800017fc00001, 0x3ff000003f800000};
    uint32_t x = 0xab125ffc;
    for (unsigned row = 0; row < std::size(input); ++row) {
        for (auto& word : input[row]) {
            x ^= x << 13; x ^= x >> 17; x ^= x << 5;
            word = x;
        }
        if (row < std::size(edges) * std::size(edges)) {
            std::memcpy(input[row], &edges[row % std::size(edges)], 8);
            std::memcpy(input[row] + 8, &edges[row / std::size(edges)], 8);
        }
        input[row][31] = row;
    }
    if (fault) {
        const auto page = getpagesize();
        if (ripLoadFault) {
            boundary = guest + 65536;
            if (mprotect(boundary, page, PROT_NONE)) fail("RIP-relative guard page");
        } else {
            auto* p = static_cast<uint8_t*>(mmap(nullptr, page * 2, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0));
            if (p == MAP_FAILED || mprotect(p + page, page, PROT_NONE)) fail("guard page");
            boundary = p + page;
            const float two = 2;
            std::memcpy(boundary - 4, &two, 4);
        }
        input[0][0] = 0x40800000;
        struct sigaction action {};
        action.sa_sigaction = guardFault;
        action.sa_flags = SA_SIGINFO;
        if (sigaction(SIGSEGV, &action, nullptr) || sigaction(SIGBUS, &action, nullptr)) fail("guard handler");
    }
    Handler handler;
    handler.info.FileId = 1;
    handler.info.Filename = "scalar.exe";
    SignalDelegator signals;
    Allocator::mmap = mapMemory;
    LogMan::Throw::InstallHandler(fail);
    setenv("MADEIRA_FEX_CB_SAMPLE", "0", 1);
    Threads::Thread::SetInternalPointers({worker, [] {}});
    Config::Initialize();
#ifdef FEX_GUEST_WINDOW
    if (single && (!windowBase || strncmp(it->name, "hit-32-", 7))) fail("wrong i686 fixture");
    if (!single && !timed && strcmp(it->name, "wow32") && strcmp(it->name, "registers") &&
        strncmp(it->name, "wow-lanes-", 10) && strcmp(it->name, "wow-masks") &&
        strcmp(it->name, "wow-absolute")) fail("wrong i686 fixture");
    Config::Set(Config::CONFIG_IS64BIT_MODE, "0");
    Config::Set(Config::CONFIG_GUEST32BASE, std::to_string(windowBase).c_str());
#else
    if (single && strncmp(it->name, "hit-64-", 7)) fail("wrong x64 fixture");
    Config::Set(Config::CONFIG_IS64BIT_MODE, "1");
#endif
    if (single) {
        Config::Set(Config::CONFIG_DISKCACHE, "0");
        Config::Set(Config::CONFIG_SMCCHECKS, "0");
    }
    if (disk) {
        Config::Set(Config::CONFIG_DISKCACHEPATH, "disk/");
        Config::Set(Config::CONFIG_DISKCACHEPRUNESTALEENTRIES, "0");
        Config::Set(Config::CONFIG_DISKCACHE, "1");
    }
    if (!strcmp(argv[2], "smc")) Config::Set(Config::CONFIG_SMCCHECKS, "2");
    if (!strcmp(argv[2], "tso")) Config::Set(Config::CONFIG_VECTORTSOENABLED, "1");
    if (single || !strcmp(argv[2], "gpr-tso") || !strcmp(argv[2], "no-tso")) {
        Config::Set(Config::CONFIG_TSOENABLED, !strcmp(argv[2], "gpr-tso") ? "1" : "0");
        Config::Set(Config::CONFIG_VECTORTSOENABLED, "0");
    }
    HostFeatures host {};
#ifdef FEX_GUEST_WINDOW
    host.ProcessFeatures.HostType = HostFeatures::HostTypeEnum::Wow64;
    host.ProcessFeatures.Is64BitMode = false;
#else
    host.ProcessFeatures.HostType = HostFeatures::HostTypeEnum::Linux;
    host.ProcessFeatures.Is64BitMode = true;
#endif
    host.DCacheLineLog2 = 4;
    host.SupportsAtomics = feature("hw.optional.arm.FEAT_LSE");
    host.SupportsFlagM = feature("hw.optional.arm.FEAT_FlagM");
    host.SupportsFlagM2 = feature("hw.optional.arm.FEAT_FlagM2");
    host.SupportsRCPC = feature("hw.optional.arm.FEAT_LRCPC");
#ifdef FEX_GUEST_WINDOW
    // The WoW64 build keeps AFP on supported chips and folds each
    // displacement before applying the guest base. Test without LRCPC2.
    host.SupportsAFP = strcmp(argv[2], "noafp") && feature("hw.optional.arm.FEAT_AFP");
    Config::Set(Config::CONFIG_X87REDUCEDPRECISION, "1");
    Config::Set(Config::CONFIG_STRICTINPROCESSSPLITLOCKS, "1");
#else
    host.SupportsTSOImm9 = feature("hw.optional.arm.FEAT_LRCPC2");
#endif
    host.SupportsAVXInst = it->avx;
#ifdef CHECK_SCALAR_FOLD
    // i686 AVX kernels exercise a fallback outside the advertised WoW64 ISA.
    const bool folds = !probe && !disk && !record && strcmp(argv[2], "off") && (host.ProcessFeatures.Is64BitMode || !it->avx);
    host.FoldScalarInserts = folds && !host.SupportsAFP;
    host.FoldBitfields = folds;
    host.FoldSIMD = folds;
#ifdef CHECK_VECTOR_MASKS
    // Isolated probes leave the old switches off. Request the new bits even
    // under SMC/map, so the translator itself must choose the old path.
    host.FoldMovmskps = probe ? (!strcmp(probe, "sign") || !strcmp(probe, "both")) : folds && strcmp(argv[2], "smc");
    host.FoldBlendMask = probe ? (!strcmp(probe, "blend") || !strcmp(probe, "both")) : folds && strcmp(argv[2], "smc");
#endif
#if defined(CHECK_WOW_ABSOLUTE) && defined(FEX_GUEST_WINDOW)
    host.FoldWow64Absolute = probe ? !strcmp(probe, "absolute") : folds && strcmp(argv[2], "smc");
#endif
#ifdef CHECK_SCALAR_MASK
    if (single) {
        // Only the negative control requests a mask without the scalar prerequisite.
        host.FoldScalarInserts = !host.SupportsAFP && (!strcmp(probe, "scalar") || !strcmp(probe, "mask"));
        host.FoldScalarMask = !strcmp(probe, "mask") || !strcmp(probe, "mask-only");
    } else {
        host.FoldScalarMask = host.FoldScalarInserts && strcmp(argv[2], "smc");
    }
#endif
#ifdef CHECK_INTEGER_FOLDS
    const bool combined = folds && strcmp(argv[2], "smc");
    host.FoldNarrowCompare = single ? !strcmp(probe, "compare") : combined;
    host.FoldNarrowShift = single ? !strcmp(probe, "extract") : combined;
    host.FoldShiftALU = single ? !strcmp(probe, "shift") : combined;
    host.FoldProductALU = single ? !strcmp(probe, "product") : combined;
#endif
    host.FoldLEA = folds && host.ProcessFeatures.Is64BitMode;
#ifndef FEX_GUEST_WINDOW
    host.FoldBranchMoves = host.FoldSetCC = folds && strcmp(argv[2], "smc");
#ifdef CHECK_RIP_LOADS
    host.FoldRIPLoads = folds && strcmp(argv[2], "smc");
#endif
#endif
#endif
    host.CPUMIDRs.resize(8);
    auto ctx = Context::Context::CreateNewContext(host);
#ifdef FEX_GUEST_WINDOW
    if (static_cast<Context::ContextImpl*>(ctx.get())->GetGuestBase() != windowBase) fail("wrong guest base");
#endif
    ctx->SetSignalDelegator(&signals);
    ctx->SetSyscallHandler(&handler);
    if (!ctx->InitCore()) fail("core");
    if (single || !strcmp(argv[2], "gpr-tso") || !strcmp(argv[2], "no-tso")) {
        ctx->SetHardwareTSOSupport(false);
        auto* impl = static_cast<Context::ContextImpl*>(ctx.get());
        if (single && (impl->DiskCache.IsReadingDiskCache() || impl->DiskCache.IsWritingDiskCache()))
            fail("unexpected disk cache");
        if (impl->IsAtomicTSOEnabled() != !strcmp(argv[2], "gpr-tso") || impl->IsVectorAtomicTSOEnabled())
            fail("unexpected TSO configuration");
    }
    if (record) ctx->SetCodeMapWriter(fextl::make_unique<CodeMapWriter>(handler));
    auto* thread = ctx->CreateThread();
    if (!thread) fail("thread");
    auto& state = thread->CurrentFrame->State;
    Core::CPUState::gdt_segment segment {};
    segment.L = host.ProcessFeatures.Is64BitMode;
    segment.P = segment.S = 1;
    segment.Type = 11;
    state.cs_idx = 0;
    state.segment_arrays[0] = &segment;
    auto* shadow = mmap(nullptr, Thread::CALLRET_STACK_SIZE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (shadow == MAP_FAILED) fail("shadow stack");
    thread->CallRetStackBase = static_cast<uint8_t*>(shadow);
    state.callret_sp = reinterpret_cast<uintptr_t>(shadow) + Thread::CALLRET_DEFAULT_OFFSET;
    if (timed) {
        if (it->width == sizeof(double)) measure<double>(ctx.get(), thread, *it);
        else if (it->width == sizeof(float)) measure<float>(ctx.get(), thread, *it);
        else fail("unexpected element width");
    } else {
        state.rip = handler.base;
        state.gregs[REG_RSP] = guestAddress(stack + sizeof stack - 64);
        state.gregs[REG_RDI] = guestAddress(input);
        state.gregs[REG_RSI] = guestAddress(output);
#ifndef FEX_GUEST_WINDOW
        state.gregs[REG_R8] = reinterpret_cast<uintptr_t>(boundary);
#endif
        state.gregs[REG_RCX] = std::size(input);
        ctx->CompileRIP(thread, handler.base);
        const unsigned cold = handler.lookups;
        ctx->CompileRIP(thread, handler.base);
        if (handler.lookups != cold) fail("unexpected hot lookup");
        if (record) {
            ctx->FlushAndCloseCodeMap();
            std::ifstream file(handler.path, std::ios::binary);
            auto map = CodeMap::ParseCodeMap(file);
            if (!file.eof() || !map.contains(1) || map.at(1).Filename != handler.info.Filename ||
                !map.at(1).Blocks.contains(0)) fail("missing map entry");
            unlink(handler.path);
        }
        auto bytes = static_cast<Context::ContextImpl*>(ctx.get())->GetLatest()->AllocatedSpaceUsed();
        if (probe) {
            auto* impl = static_cast<Context::ContextImpl*>(ctx.get());
            writeFEXImage(impl->GetLatest()->GetBufferBase(), bytes, impl->Dispatcher->GetExitFunctionLinkerAddress(),
                          *thread->LookupCache->Shared);
        }
        for (auto [p, n] : executable) if (mprotect(p, n, PROT_READ | PROT_EXEC)) fail("protect");
        execute(ctx.get(), thread);
        if (fault) fail("missing guard fault");
        if (probe) std::fwrite(&status, sizeof(status), 1, stdout);
        else std::printf("%u %zu %llu\n", cold, bytes, status);
        std::fwrite(input, 1, sizeof input, stdout);
        std::fwrite(output, 1, sizeof output, stdout);
    }
    ctx->DestroyThread(thread);
    ctx.reset();
    Config::Shutdown();
    munmap(shadow, Thread::CALLRET_STACK_SIZE);
#ifndef FEX_GUEST_WINDOW
    if (mach_vm_deallocate(mach_task_self(), region, guestBytes) != KERN_SUCCESS) fail("guest unmap");
#endif
}
