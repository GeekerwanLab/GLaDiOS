#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Exercise EA's paired 32 GiB reservations in the restored Wine address-space model."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile


# Keep the original 16 GiB, listed-browser and soft-pool checks. EA_CEF_KEEP
# exports the exact code they compiled, including the real allocator's EA
# routing, boot holds, process recognition, view model and owner retirement.
CASES = r"""
#define main upstream_main
#include "ea.c"
#undef main
#include "layout.h"
#define CHECK(expr) do { if (!(expr)) FAIL("pools.c:%d failed: %s\n", __LINE__, #expr); } while (0)

#define ASK (32 * GB)
#define HINT (1025 * ASK)

static void v8_scope(PEB *owner, int expected)
{
    const ULONG_PTR real = 512 * GB - 1;
    cur_peb = owner;
    int browser = ios_ea_v8_owner();
    CHECK(browser == expected);
    CHECK(ios_sc2_reported_highest(real, 0, ios_sc_layout_mode, browser)
          == (expected ? 2048 * GB - 1 : real));
    CHECK(ios_sc2_reported_highest(4 * GB - 1, 1, ios_sc_layout_mode, browser) == 4 * GB - 1);
    CHECK(ios_sc2_reported_highest(4096 * GB - 1, 0, ios_sc_layout_mode, browser) == 4096 * GB - 1);
}

/* Unmatched requests stay with the normal allocator. Refusals must also
 * prevent the soft path from assigning a view already occupied by a pool. */
static void no_grant(PEB *owner, SIZE_T size, uintptr_t hint, ULONG type, ULONG protect, int refuse)
{
    int before = ios_ea_grant_n, regions = nrg;
    unsigned held = ios_sc2_held;
    void *base = NULL;
    SIZE_T reported = 0;
    NTSTATUS status = 99;
    cur_peb = owner;
    int taken = ios_ea_route((void *)hint, size, type, protect, &base, &reported, &status);
    if (taken != refuse)
        FAIL("expected %s for %zu MiB, hint %#lx, type %#x, protect %#x, holds %#x, grants %d\n",
             refuse ? "refusal" : "pass-through", size >> 20, (unsigned long)hint,
             type, protect, held, before);
    if (refuse) {
        CHECK(status == STATUS_NO_MEMORY);
        CHECK(ios_ea_refused_now && ios_ea_slot_busy(IOS_SC2_E_BASE, 0));
    }
    CHECK(ios_ea_grant_n == before && nrg == regions && ios_sc2_held == held);
}

static void refused(PEB *owner, SIZE_T size, uintptr_t hint)
{
    no_grant(owner, size, hint, MEM_RESERVE, PAGE_NOACCESS, 1);
}

static void check_policy(int enabled, int single)
{
    boot(0);
    app_cases(enabled ? "app-on" : "app-off");
    if (!single) {
        ios_sc_layout_mode = 1;
        app_cases("app-off");
        ios_sc_layout_mode = 2;
        ios_sc2_rdr2 = 1;
        app_cases("app-off");
        ios_sc2_rdr2 = 0;
        app_cases(enabled ? "app-on" : "app-off");
    }
    if (!enabled) return;

    PEB *browser = make_peb(0, "C:\\EA\\EADesktop.exe");
    PEB *child = make_peb(1, "C:\\EA\\EACefSubProcess.exe");
    cur_peb = browser;
    CHECK(ios_ea_cef_app() == 1);
    EXPECT_ROUTE(browser, ASK, HINT, IOS_SC2_E_BASE, 4 * GB);
    CHECK(IOS_SC2_L_BASE + ASK / 2 == IOS_SC2_J2_BASE);
    CHECK(hold_is(IOS_SC2_J2_BASE, 8 * GB));
    // A failure on either view must leave both slots reusable. Nothing
    // should be published for the failed ask or passed to the soft path.
    for (int i = 0; i < 2; i++) {
        fail_ea_view = i ? IOS_SC2_J2_BASE : IOS_SC2_L_BASE;
        refused(browser, ASK, HINT + ASK);
        CHECK(hold_is(IOS_SC2_L_BASE, 4 * GB) && hold_is(IOS_SC2_J2_BASE, 8 * GB));
        CHECK(ios_ea_mine(browser) == (1u << IOS_EA_GLUED1));
        fail_ea_view = 0;
    }
    EXPECT_ROUTE(browser, ASK, HINT + ASK, IOS_SC2_L_BASE, 4 * GB);
    // Observed in EA Desktop. The metadata commit one page into the BRP
    // half must land in a real Wine view, not in a native address hold.
    MEMORY_BASIC_INFORMATION mbi;
    void *page = (void *)(IOS_SC2_L_BASE + ASK / 2 + 4096);
    CHECK(view_is(IOS_SC2_J2_BASE, 8 * GB) && hold_is(IOS_SC2_J2L_BASE, 8 * GB));
    CHECK(!NtQueryVirtualMemory(NtCurrentProcess(), page, MemoryBasicInformation, &mbi, sizeof(mbi), NULL));
    CHECK((uintptr_t)mbi.AllocationBase == IOS_SC2_J2_BASE && mbi.State != MEM_FREE);
    CHECK(hold_is(IOS_SC2_CAGE_BASE, 8 * GB - 65536));
    CHECK(ios_ea_grant_n == 3 && (ios_ea_mine(browser) & (1u << IOS_EA_BRP)));
    v8_scope(browser, 1);
    cur_peb = child;
    CHECK(ios_ea_cef_app() == 2);
    CHECK(ios_ea_slot_busy(IOS_SC2_E_BASE, 0) && ios_ea_slot_busy(IOS_SC2_L_BASE, 0));
    CHECK(ios_ea_slot_busy(IOS_SC2_J2_BASE, 0));
    v8_scope(child, 0);
    ios_ea_grants_owner_died(child);
    CHECK(!ios_ea_grant_dead_n && !ios_ea_mine(child));
    v8_scope(browser, 1);
    EXPECT_ROUTE(browser, ASK, HINT + 2 * ASK, IOS_SC2_E_BASE, 4 * GB);
    NTSTATUS status;
    CHECK(ios_ea_release_cage((void *)IOS_SC2_E_BASE, &status) && !status);
    CHECK(view_is(IOS_SC2_J2_BASE, 8 * GB));
    CHECK(hold_is(IOS_SC2_CAGE_BASE, 8 * GB - 65536));
    ios_ea_grants_owner_died(browser);
    CHECK(ios_ea_grant_dead_n == 3);
    PEB *next = make_peb(2, "C:\\EA\\EADesktop.exe");
    EXPECT_ROUTE(next, ASK, HINT, IOS_SC2_E_BASE, 4 * GB);
    CHECK(!ios_ea_grant_dead_n && hold_is(IOS_SC2_J2_BASE, 8 * GB));
    EXPECT_ROUTE(next, ASK, HINT + ASK, IOS_SC2_L_BASE, 4 * GB);
    CHECK(view_is(IOS_SC2_J2_BASE, 8 * GB) && !ios_ea_mine(browser));
}

int main(int argc, char **argv)
{
    if (argc == 2) {
        int single = !strcmp(argv[1], "single");
        check_policy(single || !strcmp(argv[1], "on"), single);
        return 0;
    }
    PEB *a = make_peb(0, "C:\\EA\\EADesktop.exe");
    PEB *b = make_peb(1, "C:\\EA\\eadesktop.EXE");
    PEB *listed = make_peb(2, "C:\\Apps\\X-Plane.exe");
    boot(0);
    cur_peb = listed;
    CHECK(ios_ea_cef_app() == 1);
    no_grant(listed, ASK, HINT, MEM_RESERVE, PAGE_NOACCESS, 0);
    cur_peb = a;
    CHECK(ios_ea_cef_app() == 1);
    no_grant(a, ASK, 0, MEM_RESERVE, PAGE_NOACCESS, 0);
    no_grant(a, ASK, HINT + 16 * GB, MEM_RESERVE, PAGE_NOACCESS, 0);
    no_grant(a, ASK, HINT - 65536, MEM_RESERVE, PAGE_NOACCESS, 0);
    no_grant(a, 2 * ASK - 65536, 0, MEM_RESERVE, PAGE_NOACCESS, 0);
    no_grant(a, ASK, HINT, MEM_RESERVE | MEM_COMMIT, PAGE_NOACCESS, 0);
    no_grant(a, ASK, HINT, MEM_RESERVE, 4 /* PAGE_READWRITE */, 0);
    for (ios_sc_layout_mode = 0; ios_sc_layout_mode < 2; ios_sc_layout_mode++)
        no_grant(a, ASK, HINT, MEM_RESERVE, PAGE_NOACCESS, 0);
    ios_sc2_rdr2 = 1;
    no_grant(a, ASK, HINT, MEM_RESERVE, PAGE_NOACCESS, 0);
    ios_sc2_rdr2 = 0;

    for (int slot = IOS_SC2_E; slot <= IOS_SC2_OILPAN; slot++) {
        boot(0);
        ios_sc2_unhold(slot);
        refused(a, ASK, HINT);
    }
    boot(0);
    EXPECT_ROUTE(a, log_asks[0].size, log_asks[0].hint, IOS_SC2_E_BASE, 4 * GB);
    refused(a, ASK, HINT);
    v8_scope(a, 0);
    CHECK(ios_sc2_ex_cage(8 * GB, MEM_RESERVE, PAGE_NOACCESS, 0, 0, 0, 0, 1));
    CHECK(!ios_sc2_ex_cage(8 * GB, MEM_RESERVE, PAGE_NOACCESS, 0, 0, 0, 0, 0));
    CHECK(!ios_sc2_ex_cage(8 * GB, MEM_COMMIT, PAGE_NOACCESS, 0, 0, 0, 0, 1));
    CHECK(!ios_sc2_ex_cage(8 * GB, MEM_RESERVE, PAGE_NOACCESS, 0, 0, 4 * GB, 0, 1));
    CHECK(!ios_sc2_ex_cage(4 * GB, MEM_RESERVE, PAGE_NOACCESS, 0, 0, 0, 0, 1));

    for (int split = 0; split <= 1; split++) {
        boot(split);
        unsigned initial = ios_sc2_held;
        EXPECT_ROUTE(a, ASK, HINT, IOS_SC2_E_BASE, 4 * GB);
        v8_scope(a, 0);
        refused(b, ASK, HINT);  /* another process cannot claim the second half */
        refused(a, log_asks[0].size, log_asks[0].hint);
        refused(a, log_asks[1].size, log_asks[1].hint);
        EXPECT_ROUTE(a, ASK, HINT + ASK, IOS_SC2_L_BASE, 4 * GB);
        v8_scope(a, 1);
        v8_scope(b, 0);
        v8_scope(listed, 0);
        ios_sc_layout_mode = 1;
        v8_scope(a, 0);
        ios_sc_layout_mode = 2;
        ios_sc2_rdr2 = 1;
        v8_scope(a, 0);
        ios_sc2_rdr2 = 0;
        CHECK(ios_ea_grant_n == 3 && !ios_ea_refused_now);
        CHECK(view_is(IOS_SC2_J2_BASE, 8 * GB));
        CHECK(hold_is(IOS_SC2_J2L_BASE, 8 * GB) && hold_is(IOS_SC2_CAGE_BASE, 8 * GB - 65536));
        unsigned paired = (1u << IOS_SC2_E) | (1u << IOS_SC2_L) | (1u << IOS_SC2_J2);
        CHECK(ios_sc2_held == (initial & ~paired));
        refused(b, ASK, HINT + 2 * ASK);
        no_grant(a, ASK, HINT + 2 * ASK, MEM_RESERVE | MEM_COMMIT, PAGE_NOACCESS, 0);
        EXPECT_ROUTE(a, ASK, HINT + 2 * ASK, IOS_SC2_E_BASE, 4 * GB);
        CHECK(ios_ea_grant_n == 4 && view_is(IOS_SC2_OILPAN_BASE, 4 * GB));
        v8_scope(a, 1);
        CHECK(IOS_SC2_OILPAN_BASE == IOS_SC2_E_BASE + ASK / 2);
        CHECK(view_is(IOS_SC2_L_BASE, 4 * GB));
        CHECK(ios_sc2_held == (initial & ~(paired | (1u << IOS_SC2_OILPAN))));
        refused(a, ASK, HINT + 3 * ASK);
        refused(b, ASK, HINT);
        NTSTATUS status = 99;
        CHECK(!ios_ea_release_cage((void *)IOS_SC2_E_BASE, &status) && status == 99);
        cur_peb = a;
        CHECK(!ios_ea_release_cage((void *)IOS_SC2_L_BASE, &status) && status == 99);
        CHECK(ios_ea_release_cage((void *)IOS_SC2_E_BASE, &status) && status == STATUS_SUCCESS);
        CHECK(ios_ea_grant_n == 3 && hold_is(IOS_SC2_OILPAN_BASE, 4 * GB));
        CHECK(view_is(IOS_SC2_E_BASE, 4 * GB) && view_is(IOS_SC2_L_BASE, 4 * GB));
        CHECK(!ios_ea_release_cage((void *)IOS_SC2_E_BASE, &status));
        EXPECT_ROUTE(a, ASK, HINT + 2 * ASK, IOS_SC2_E_BASE, 4 * GB);
        ios_ea_grants_owner_died(a);
        CHECK(ios_ea_grant_dead_n == 4);
        v8_scope(a, 0);
        CHECK(!ios_ea_release_cage((void *)IOS_SC2_E_BASE, &status));
        EXPECT_ROUTE(b, ASK, HINT, IOS_SC2_E_BASE, 4 * GB);
        CHECK(ios_ea_grant_dead_n == 0 && ios_ea_grant_n == 1);
        CHECK(hold_is(IOS_SC2_L_BASE, 4 * GB) && hold_is(IOS_SC2_OILPAN_BASE, 4 * GB));
        EXPECT_ROUTE(b, ASK, HINT + ASK, IOS_SC2_L_BASE, 4 * GB);
        EXPECT_ROUTE(b, ASK, HINT + 2 * ASK, IOS_SC2_E_BASE, 4 * GB);
        v8_scope(b, 1);
        CHECK(view_is(IOS_SC2_OILPAN_BASE, 4 * GB));
        // If the native view has already gone away, the alias release
        // must return the error without falling through to the first pool.
        void *view = (void *)IOS_SC2_OILPAN_BASE;
        SIZE_T size = 0;
        CHECK(NtFreeVirtualMemory(NtCurrentProcess(), &view, &size, MEM_RELEASE) == STATUS_SUCCESS);
        CHECK(ios_ea_release_cage((void *)IOS_SC2_E_BASE, &status));
        CHECK(status == STATUS_MEMORY_NOT_ALLOCATED && view_is(IOS_SC2_E_BASE, 4 * GB));
        refused(b, ASK, HINT + 3 * ASK);

        boot(split);
        EXPECT_ROUTE(a, ASK, HINT, IOS_SC2_E_BASE, 4 * GB);
        EXPECT_ROUTE(a, ASK, HINT + ASK, IOS_SC2_L_BASE, 4 * GB);
        ios_sc2_unhold(IOS_SC2_OILPAN);
        refused(a, ASK, HINT + 2 * ASK);
        CHECK(ios_ea_grant_n == 3 && !ios_ea_release_cage((void *)IOS_SC2_E_BASE, &status));
    }
    puts("PASS EA 32 GiB pools, V8 limits, cage release, ownership, layout isolation and restart");
    return 0;
}
"""


def main(native):
    wine = (native / "build/ntdll-unix/virtual_ios.c").read_text()
    info = wine[wine.index("void virtual_get_system_info( SYSTEM_BASIC_INFORMATION *info, BOOL wow64 )"):]
    info = info[:info.index("\n}\n")]
    assert "user_space_limit =" not in info
    assert "if (!wow64 && ios_sc_layout_mode == 2 && !ios_user_va_cap_bytes() && ios_ea_v8_owner())" in info
    assert "ios_sc2_reported_highest( real, wow64, ios_sc_layout_mode, 1 )" in info
    ex = wine[wine.index("int ea_v8 = is_jumbo && ios_sc_layout_mode == 2 && ios_sc2_ex_cage("):]
    order = [ex.index(part) for part in (
        "limit_low, limit_high, align, attributes, 1 ) && ios_ea_v8_owner();",
        "if (ea_v8) sc2 = 1;", "ios_sc_reap_dead();", "if (sc2 && ios_sc2_ex_cage(",
        "ios_cage_holdback_live ))", "st = ios_cage_grant(", "if (sc2 && !st) ios_sc_grant_note(")]
    assert order == sorted(order)
    release = wine[wine.index("NTSTATUS WINAPI NtFreeVirtualMemory( HANDLE process"):]
    start = release.index("if (type == MEM_RELEASE && !size)\n    {\n        SIZE_T served = 0;")
    target = release.index("if (base == addr && ios_ea_release_cage( base, &ea_status ))")
    assert start < target < start + 200
    assert "if (!ea_status) *size_ptr = IOS_SC_GLUED_SIZE;" in release[target:target + 200]
    assert "return ea_status;" in release[target:target + 200]
    env = {k: v for k, v in os.environ.items() if not k.startswith("MADEIRA_")}
    with tempfile.TemporaryDirectory(prefix="ideck-ea-") as tmp:
        folder = Path(tmp)
        upstream = native / "tests/host/check-ea-cef.py"
        result = subprocess.run([sys.executable, "-B", upstream],
                                env=dict(env, EA_CEF_KEEP=str(folder / "ea.c")),
                                stdout=subprocess.PIPE, text=True)
        if result.returncode:
            print(result.stdout, file=sys.stderr)
            raise SystemExit("Upstream EA CEF checks failed")
        # Fault injection in the host test's fake VM only. Leave the
        # production allocator and the upstream test run above untouched.
        fixture = folder / "ea.c"
        model = fixture.read_text()
        guard = "    if (!b) return STATUS_NO_MEMORY;"
        assert model.count(guard) == 1
        fixture.write_text("static unsigned long long fail_ea_view;\n"
                           + model.replace(guard, "    if (!b || b == fail_ea_view) return STATUS_NO_MEMORY;"))
        with (folder / "layout.h").open("w") as helper:
            for signature in ("static ULONG_PTR ios_sc2_reported_highest(", "static int ios_sc2_ex_cage("):
                start = wine.index(signature)
                helper.write(wine[start:wine.index("\n}\n", start) + 3])
        source = folder / "pools.c"
        source.write_text(CASES)
        exe = folder / "pools"
        subprocess.run(["cc", "-std=gnu11", "-O1", "-Wall", "-Wno-unused-function",
                        "-Wno-unused-variable", "-fsanitize=address,undefined",
                        "-fno-sanitize-recover=all", "-I", native / "build/ntdll-unix",
                        source, "-o", exe], check=True)
        test = subprocess.run([exe], stderr=subprocess.PIPE, text=True,
                              env=dict(env, MADEIRA_EA_CEF="1", MADEIRA_CEF_POOL_IMAGES="x-plane.exe"))
        if test.returncode:
            print(test.stderr, file=sys.stderr)
            raise SystemExit("EA 32 GiB checks failed")
        # A single-process browser can also commit at L + 16 GiB + 4 KiB.
        # Exercise both failure points and restart in the default mode too.
        subprocess.run([exe, "single"], env=dict(env, MADEIRA_EA_CEF="1"),
                       stdout=subprocess.DEVNULL, check=True)
        for enabled, cef, pools in [
            (True, "0", "1"), (False, None, "1"), (False, "0", None),
            (False, "", "1"), (False, "0", "0"), (False, "0", "1extra"),
            (False, "00", "1"), (False, "2", "1")
        ]:
            mode = env.copy()
            if cef is not None:
                mode["MADEIRA_EA_CEF"] = cef
            if pools is not None:
                mode["MADEIRA_EA_BROWSER_POOLS"] = pools
            subprocess.run([exe, "on" if enabled else "off"], env=mode,
                           stdout=subprocess.DEVNULL, check=True)
        print("PASS EA allocation with the native browser process model, opt-in and helper isolation")


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
