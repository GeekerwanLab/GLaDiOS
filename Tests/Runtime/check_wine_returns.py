# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run Wine's restored arm64 return tracing code on a synthetic syscall frame."""
from pathlib import Path
import subprocess
import sys
import tempfile

source = (Path(sys.argv[1]) / "build/ntdll-unix/signal_arm64_ios.c").read_text()


def between(text, first, last, pos=0):
    start = text.index(first, pos)
    return text[start:text.index(last, start)]


frame = between(source, "struct syscall_frame\n{", "\nC_ASSERT(")
init = between(source, "    {\n        static int announced;", "\n#endif", source.index("void init_syscall_frame("))
callback = between(source, "__ASM_GLOBAL_FUNC( call_user_mode_callback,", "/* switch to user stack */")
assert callback.index("str wzr, [x1, #0x124]") > callback.index("sub x1, sp, #0x330")
body = between(source, '"ldr w10, [sp, #0x124]', "\n#endif", source.index("__ASM_GLOBAL_FUNC( __wine_syscall_dispatcher,"))
assert body.index("ios_record_return") < body.index("g_wine_return_count") < body.rindex("ios_return_recorded")
harness = r"""
#include <assert.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
typedef uint64_t ULONG64;
typedef uint32_t ULONG;
typedef struct { uint64_t lo, hi; } NEON128;
""" + frame + r"""
_Static_assert(offsetof(struct syscall_frame, return_tick) == 0x124, "tick");
_Static_assert(sizeof(struct syscall_frame) == 0x330, "frame");
struct ntdll_thread_data { int syscall_trace; };
struct test_teb { struct ntdll_thread_data GdiTebBatch; };

static unsigned initial(int trace)
{
    struct syscall_frame f, *frame = &f;
    struct test_teb t = {{trace}}, *teb = &t;
""" + init + r"""
    return f.return_tick;
}

uint64_t g_wine_return_x18, g_wine_return_pc, g_wine_return_count, g_wine_return_ring[8];
uint32_t g_wine_return_ring_idx;

#define __ASM_LOCAL_LABEL(name) "L" name
#define __ASM_NAME(name) "_" name
struct result { uint64_t status, tick; };
extern struct result record(uint32_t status, uint32_t flags, uint32_t tick, uint64_t teb, uint64_t pc);
__asm__(".text\n.globl _record\n.p2align 2\n_record:\n"
        "sub sp, sp, #0x330\n"
        "str w1, [sp, #0x10c]\n"
        "str w2, [sp, #0x124]\n"
        "str x3, [sp, #0x90]\n"
        "str x4, [sp, #0x100]\n"
""" + body + r"""
        "ldr w1, [sp, #0x124]\n"
        "add sp, sp, #0x330\n"
        "ret\n");

int main(void)
{
    unsetenv("MADEIRA_LEAN_DIAG");
    assert(initial(0) == 0);
    setenv("MADEIRA_LEAN_DIAG", "", 1);
    assert(initial(0) == 0);
    setenv("MADEIRA_LEAN_DIAG", "0", 1);
    assert(initial(0) == 0);
    setenv("MADEIRA_LEAN_DIAG", "1", 1);
    assert(initial(0) == 1 && initial(1) == 0);
    uint32_t ticks[] = {0, 1, 63, UINT32_MAX - 3};
    const uint32_t statuses[] = {0, 0x102, 0x40000000, 0x80000005, 0xc000001c};
    uint64_t count = 0, last_teb = 0, last_pc = 0, ring[8] = {0};
    g_wine_return_ring_idx = UINT32_MAX - 2;
    for (unsigned i = 0; i < 8192; i++) {
        unsigned t = i % 4;
        uint32_t tick = ticks[t], flags = i % 37 ? 0 : 2;
        uint32_t status = statuses[i % 5];
        uint64_t teb = 0x7000000000ull + t * 65536, pc = 0x100000000ull + 4 * i;
        int ordinary = !flags && status < 0x80000000u;
        if (!ordinary || tick <= 8 || !(tick & 63)) {
            last_teb = teb;
            last_pc = pc;
            ring[(UINT32_MAX - 2 + count) & 7] = pc;
            count++;
        }
        if (ordinary && tick) ticks[t] = tick == UINT32_MAX ? 1 : tick + 1;
        struct result result = record(status, flags, tick, teb, pc);
        assert((uint32_t)result.status == status && result.tick == ticks[t]);
        assert(g_wine_return_count == count && g_wine_return_ring_idx == (uint32_t)(UINT32_MAX - 2 + count));
        assert(g_wine_return_x18 == last_teb && g_wine_return_pc == last_pc);
        assert(!memcmp(ring, g_wine_return_ring, sizeof ring));
    }
    uint64_t before = g_wine_return_count;
    uint32_t tick = initial(0);
    for (unsigned i = 0; i < 4096; ++i) tick = record(0, 0, tick, 0, i).tick;
    assert(g_wine_return_count - before == 72);
    puts("Wine arm64 return history, status, debug override and wrap passed (72 records for 4096 ordinary returns)");
}
"""
with tempfile.TemporaryDirectory() as folder:
    path = Path(folder) / "trace.c"
    exe = path.with_suffix("")
    path.write_text(harness)
    subprocess.run(["xcrun", "clang", "-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror",
                    path, "-o", exe], check=True)
    subprocess.run([exe], check=True)

    # The quick switch must persist a zero. Removing the key restores lean
    # diagnostics. Run the real config parser and writer in this test directory.
    app = Path(sys.argv[1]) / "app/Madeira"
    config = (app / "MadeiraConfig.swift").read_text()
    documents = "FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first"
    if config.count(documents) != 1:
        raise ValueError("Cannot redirect Wine settings to a temporary directory")
    config = config.replace(documents, "URL(fileURLWithPath: CommandLine.arguments[1])")
    sections = (app / "BCDSettingsSections.swift").read_text()
    diagnostic = between(sections, "enum BCDDiagnostic:", "\nstruct BCDLiveLogPreferences")
    live = (app / "BCDSettingsLive.swift").read_text()
    keys = between(live, "    static let diagnostics: [BCDDiagnostic: String]", "\n}")
    methods = between(live, "    func diagnostic(_ item:", "    var crashTuning:")
    swift = Path(folder) / "main.swift"
    swift.write_text(config + "\n" + diagnostic + """
struct LogStore {
    static let shared = LogStore()
    func log(_ line: String) {}
}
enum BCDLiveKey {
""" + keys + """
}
final class Switches {
    var configTick = 0
""" + methods + """
}
let temp = URL(fileURLWithPath: CommandLine.arguments[1])
precondition(MadeiraConfig.url?.path == temp.appendingPathComponent("bcd.cfg").path)
let switches = Switches()
for item in BCDDiagnostic.allCases {
    let name = BCDLiveKey.diagnostics[item]!
    unsetenv(name)
    precondition(switches.diagnostic(item) == (item == .lean))
    switches.setDiagnostic(item, true)
    precondition(switches.diagnostic(item))
    switches.setDiagnostic(item, false)
    precondition(!switches.diagnostic(item))
    precondition(MadeiraConfig.get("env." + name) == (item == .lean ? "0" : nil))
}
setenv("MADEIRA_LEAN_DIAG", "1", 1)
precondition(!switches.diagnostic(.lean))
print("Wine diagnostics default and explicit opt-out persisted")
""")
    binary = Path(folder) / "switches"
    subprocess.run(["xcrun", "swiftc", swift, "-o", binary], check=True)
    subprocess.run([binary, folder], check=True)
