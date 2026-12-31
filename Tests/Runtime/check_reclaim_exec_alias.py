# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Ensure [0x7C,0x80) reclaim recovery skips executable and JIT pool aliases."""
from pathlib import Path
import subprocess
import sys
import tempfile

source = (Path(sys.argv[1]) / "build/ntdll-unix/signal_arm64_ios.c").read_text()

# Structural check: the anon-store 4 KB vprot guard must sit inside
# ios_anon_store_flush_on() && !in_jit before handing off to FEX, and the
# exec-alias guard must sit after anon_store_handed and before reclaim
# recovery's mprotect(RW) / zero-fill path.
anon_flush_idx = source.index("if (ios_anon_store_flush_on() && !in_jit)")
vprot_guard_idx = source.index(
    "(ios_reclaim_page_vprot( (unsigned long long)fault_addr ) & 0x7eu) != 0x22u",
    anon_flush_idx,
)
anon_goto_idx = source.index("goto anon_store_handed;", vprot_guard_idx)
handed_idx = source.index("anon_store_handed:", anon_goto_idx)
rw_guard_idx = source.index("ios_jit_low_rw_contains( (uintptr_t)fa )", handed_idx)
band_idx = source.index("fa >= 0x7C00000000ULL && fa < 0x8000000000ULL", rw_guard_idx)
exec_guard_idx = source.index("if (ios_addr_in_exec_alias( (uintptr_t)fa ))", band_idx)
rr_idx = source.index("static volatile uint64_t rr_pg[16] = {0};", exec_guard_idx)
mprotect_idx = source.index("mprotect( (void *)(uintptr_t)pg, RR_PAGE, PROT_READ | PROT_WRITE )", rr_idx)
skip_label_idx = source.index("skip_reclaim_band: ;", mprotect_idx)
assert anon_flush_idx < vprot_guard_idx < anon_goto_idx < handed_idx < rw_guard_idx < band_idx < exec_guard_idx < rr_idx < mprotect_idx < skip_label_idx
assert "static int ios_addr_in_exec_alias( uintptr_t addr );" in source[:handed_idx]

# Extract the real ios_addr_in_exec_alias helper and the reclaim guard block.
helper_start = source.index("static int ios_addr_in_exec_alias( uintptr_t addr )\n{")
helper_end = source.index("\n}\n", helper_start) + 3
helper_fn = source[helper_start:helper_end]

rw_block_start = source.rindex("\n                {\n", rw_guard_idx - 600, rw_guard_idx)
guard_snippet = source[rw_block_start:rr_idx]

harness = r"""
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

void *ios_jit_rx_base_global = (void *)(uintptr_t)0x7c10000000ULL;
void *ios_jit_rw_base_global = (void *)(uintptr_t)0x7c20000000ULL;
size_t ios_jit_pool_size_global = 0x10000000ULL;

static int g_low_rx_hit;
static int g_low_rw_hit;
static uintptr_t g_anon_alias_va;
static int g_alias_lookup_calls;

static int ios_jit_low_contains(uintptr_t addr) {
    return g_low_rx_hit && addr >= 0x7c30000000ULL && addr < 0x7c31000000ULL;
}

static int ios_jit_low_rw_contains(uintptr_t addr) {
    return g_low_rw_hit && addr >= 0x7c40000000ULL && addr < 0x7c41000000ULL;
}

static uintptr_t ios_jit_anon_alias_lookup(uintptr_t addr) {
    g_alias_lookup_calls++;
    return (g_anon_alias_va && addr == g_anon_alias_va) ? 0x706c7f0000ULL : 0;
}

""" + helper_fn + r"""

static int run_reclaim_guard(int handled, uint64_t fa, uint64_t fault_pc) {
    int reclaim_ran = 0;
""" + guard_snippet + r"""
        reclaim_ran = 1;
    }
skip_reclaim_band: ;
    return reclaim_ran;
}

int main(void) {
    /* 1. Steered V8 anonymous RWX alias in [0x7C,0x80) must skip reclaim. */
    g_low_rx_hit = 0; g_low_rw_hit = 0;
    g_anon_alias_va = 0x7d8d840000ULL; g_alias_lookup_calls = 0;
    assert(run_reclaim_guard(0, 0x7d8d840000ULL, 0x12b2e2d04ULL) == 0);
    assert(g_alias_lookup_calls == 1);

    /* 2. Even if pool RW base is NULL, anonymous RWX alias must still skip reclaim. */
    void *saved_rw = ios_jit_rw_base_global;
    ios_jit_rw_base_global = NULL;
    g_alias_lookup_calls = 0;
    assert(run_reclaim_guard(0, 0x7d8d840000ULL, 0x12b2e2d04ULL) == 0);
    assert(g_alias_lookup_calls == 1);
    ios_jit_rw_base_global = saved_rw;

    /* 3. Pool RX and pool-low RX inside [0x7C,0x80) must skip reclaim. */
    g_anon_alias_va = 0; g_low_rx_hit = 1;
    assert(run_reclaim_guard(0, 0x7c10004000ULL, 0x12b2e2d04ULL) == 0);
    assert(run_reclaim_guard(0, 0x7c30004000ULL, 0x12b2e2d04ULL) == 0);

    /* 4. Pool RW and pool-low RW inside [0x7C,0x80) must skip reclaim. */
    g_low_rx_hit = 0; g_low_rw_hit = 1;
    assert(run_reclaim_guard(0, 0x7c20004000ULL, 0x12b2e2d04ULL) == 0);
    assert(run_reclaim_guard(0, 0x7c40004000ULL, 0x12b2e2d04ULL) == 0);

    /* 5. Plain FEX host-arena page with no alias enters reclaim. */
    g_low_rx_hit = 0; g_low_rw_hit = 0; g_anon_alias_va = 0;
    g_alias_lookup_calls = 0;
    assert(run_reclaim_guard(0, 0x7c59400000ULL, 0x12b2e2d04ULL) == 1);
    assert(g_alias_lookup_calls == 1);

    /* 6. Faults outside [0x7C,0x80), already handled, or at fault_pc short-circuit. */
    g_alias_lookup_calls = 0;
    assert(run_reclaim_guard(0, 0x708dd90000ULL, 0x122d4ca04ULL) == 0);
    assert(run_reclaim_guard(1, 0x7c59400000ULL, 0x12b2e2d04ULL) == 0);
    assert(run_reclaim_guard(0, 0x7d8d840000ULL, 0x7d8d840000ULL) == 0);
    assert(g_alias_lookup_calls == 0);

    printf("check_reclaim_exec_alias OK\n");
    return 0;
}
"""

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    src = root / "reclaim_exec_alias.c"
    binary = root / "reclaim-exec-alias"
    src.write_text(harness)
    subprocess.run(
        ["xcrun", "clang", "-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror",
         str(src), "-o", str(binary)],
        check=True,
    )
    subprocess.run([str(binary)], check=True)
