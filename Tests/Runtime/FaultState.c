// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Exercise the restored Wine emulators. Only the test's own memory is used.
#include <assert.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#ifdef TEST_HIGH_VA
#define main high_va_registry_main
#include "HighVA.c"
#undef main
#endif

static int gets_neon, sets_neon, read_error, write_error;
static arm_neon_state64_t regs;
static kern_return_t capture(thread_t thread, int flavor, thread_state_t state, mach_msg_type_number_t *count)
{
    assert(thread == 17 && flavor == ARM_NEON_STATE64 && *count == ARM_NEON_STATE64_COUNT);
    gets_neon++;
    if (read_error == 1) return KERN_FAILURE;
    if (read_error == 2) (*count)--;
    memcpy(state, &regs, *count * sizeof(natural_t));
    return KERN_SUCCESS;
}
static kern_return_t publish(thread_t thread, int flavor, thread_state_t state, mach_msg_type_number_t count)
{
    assert(thread == 17 && flavor == ARM_NEON_STATE64 && count == ARM_NEON_STATE64_COUNT);
    sets_neon++;
    if (write_error) return KERN_FAILURE;
    memcpy(&regs, state, sizeof(regs));
    return KERN_SUCCESS;
}

#define thread_get_state capture
#define thread_set_state publish
#define REGn_sig(r, context) ((context)->uc_mcontext->__ss.__x[r])
#define PC_sig(context) ((context)->uc_mcontext->__ss.__pc)
#define ERR(...) ((void)0)
#define IOS_SUBFLOOR_FLOOR 0x100000000ULL
#define GUEST 0x7ffe0100
static __thread int ios_neon_valid = 1;
static unsigned long long ios_subfloor_hits, ios_subfloor_unknown, ios_subfloor_refused;
static int madeira_diag_enabled;
static uintptr_t backing;
static uintptr_t ios_subfloor_translate(uint64_t addr, void *peb)
{
#ifdef TEST_HIGH_VA
    if (addr == HIGH)
    {
        assert(peb == &first || peb == &second);
        return 0;
    }
#endif
    assert(!peb);
    return addr == GUEST ? backing : 0;
}
int ios_lowalloc_translate(unsigned long long addr, unsigned long long len,
                           unsigned long long *real, void **owner)
{
    (void)addr; (void)len; (void)real; (void)owner;
    return 0;
}
uintptr_t ios_jit_anon_alias_lookup(uintptr_t addr) { (void)addr; return 0; }
void *ios_jit_translate_addr(void *ptr) { return ptr; }
#include "fault_state.h"

static __typeof__(*(((ucontext_t *)0)->uc_mcontext)) mc;
static ucontext_t context = {.uc_mcontext = &mc};
static arm_neon_state64_t saved;
static struct ios_fault_neon fault;
static uint32_t word;

static void reset(void)
{
    gets_neon = sets_neon = read_error = write_error = 0;
    fault = (struct ios_fault_neon){.thread = 17, .saved = &saved};
    memset(&mc, 0, sizeof(mc));
    memset(&regs, 0xa5, sizeof(regs));
    memset(&saved, 0xcc, sizeof(saved));
    for (unsigned i = 0; i < 32; ++i) regs.__v[i] += i;
    memset((void *)backing, 0x6c, 64);
    PC_sig(&context) = (uintptr_t)&word;
}
static int service(uint32_t opcode, struct ios_fault_neon *neon)
{
    word = opcode;
    int result = ios_subfloor_service(&context, (void *)GUEST, neon ? "mach" : "segv", NULL, neon);
    assert(ios_neon_valid == 1);
    return result;
}
/* Exercise the real dispatch gate after a failed or short NEON read. */
static int full_context(int have_neon)
{
    (void)have_neon;
#include "fault_dispatch.h"
    return 1;
}
static int x18(uint32_t insn)
{
    int rt = insn & 31, emulated = 0;
    uintptr_t ea = backing;
    struct ios_fault_neon neon = fault;
    arm_neon_state64_t neon_state;
    neon.saved = &neon_state;
#include "fault_x18.h"
    return emulated;
}

#ifdef TEST_HIGH_VA
/* Exercise the new dependency alongside the existing lazy sub-floor
 * adapter. The handler must use the guest owner and leave the next low
 * fault independent of the high-page vector snapshot. */
static void high_pages(void)
{
    struct deck_va_ref page;
    assert(reserve(&first, HIGH, PAGE_READWRITE) == DECK_VA_OK);
    assert(deck_va_pin(&first, HIGH, 32, DECK_VA_LOAD, &page) == DECK_VA_OK);
    reset();
    word = 0xac814570; /* STP Q16,Q17 */
    assert(!deck_va_mach(17, &mc.__ss, &second, HIGH) && !gets_neon);
    assert(deck_va_mach(17, &mc.__ss, &first, HIGH));
    assert(gets_neon == 1 && !sets_neon && !memcmp(&regs.__v[16], page.data, 32));
    assert(REGn_sig(11, &context) == HIGH + 32 && ios_neon_valid);
    assert(!fault.attempted);

    /* The non-pool signal fallback already owns a complete context. */
    reset();
    word = 0x3d800004;
    mc.__ns = regs;
    assert(!ios_subfloor_service(&context, (void *)HIGH, "segv", &second, NULL));
    assert(ios_subfloor_service(&context, (void *)HIGH, "segv", &first, NULL));
    assert(!gets_neon && !sets_neon && !memcmp(&regs.__v[4], page.data, 16));
    deck_va_unpin(&page);
    assert(deck_va_free(&first, HIGH, 0, 1) == DECK_VA_OK);
    assert(!ios_subfloor_service(&context, (void *)HIGH, "segv", &first, NULL));
    puts("PASS guest high pages with lazy fault state and signal fallback");
}
#endif

int main(void)
{
    size_t pg = (size_t)getpagesize();
    backing = (uintptr_t)mmap(NULL, pg * 2, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(backing != (uintptr_t)MAP_FAILED);
#ifdef TEST_HIGH_VA
    high_pages();
#endif
    reset();
    assert(service(0xb8bfc107, &fault) && REGn_sig(7, &context) == 0x6c6c6c6c); // LDAPR
    REGn_sig(21, &context) = 0x12345678;
    assert(service(0x889ffe75, &fault) && *(uint32_t *)backing == 0x12345678); // STLR
    assert(!gets_neon && !sets_neon);
    assert(ios_fault_neon_get(&fault) && full_context(ios_fault_neon_get(&fault))); // SEH fallback
    assert(gets_neon == 1 && !memcmp(&regs, &saved, sizeof(regs)));
    reset();
    arm_neon_state64_t expected = regs;
    expected.__v[3] = 0x6c6c6c6c;
    assert(service(0xbd400003, &fault)); // LDR S3, zero upper lanes
    assert(!memcmp(&regs, &expected, sizeof(regs)) && gets_neon == 1 && sets_neon == 1);
    reset();
    regs.__v[3] = 0x6c6c6c6c;
    write_error = 1;
    assert(service(0xbd400003, &fault) && gets_neon == 1 && !sets_neon); // unchanged LDR S3
    reset();
    expected = regs;
    memcpy(&expected.__v[2], (void *)backing, 32);
    assert(service(0xacc10c22, &fault)); // LDP Q2,Q3,[X1],#32
    assert(REGn_sig(1, &context) == GUEST + 32 && gets_neon == 1 && sets_neon == 1);
    assert(!memcmp(&regs, &expected, sizeof(regs)));
    reset();
    assert(service(0xac814570, &fault) && gets_neon == 1 && !sets_neon); // STP Q16,Q17,[X11],#32
    assert(REGn_sig(11, &context) == GUEST + 32 && !memcmp((void *)backing, &regs.__v[16], 32));
    reset();
    assert(service(0x3d800004, &fault) && gets_neon == 1 && !sets_neon); // STR Q4
    assert(!memcmp((void *)backing, &regs.__v[4], 16));
    for (int kind = 1; kind <= 2; ++kind) {
        reset();
        read_error = kind;
        assert(!service(0x3d800004, &fault) && !full_context(ios_fault_neon_get(&fault)));
        assert(gets_neon == 1 && !sets_neon && *(uint32_t *)backing == 0x6c6c6c6c);
        reset();
        read_error = kind;
        assert(!service(0xacc10c22, &fault) && !REGn_sig(1, &context));
        assert(!sets_neon && !ios_fault_neon_get(&fault) && gets_neon == 1);
    }
    reset();
    write_error = 1;
    assert(!service(0xacc10c22, &fault) && !REGn_sig(1, &context));
    assert(!memcmp(&regs, &saved, sizeof(regs)) && gets_neon == 1 && sets_neon == 1);
    reset();
    assert(!mprotect((void *)(backing + pg), pg, PROT_NONE));
    backing += pg - 16;
    assert(!service(0xac814570, &fault) && !gets_neon && !sets_neon); // crosses into an unreadable page
    backing -= pg - 16;
    reset();
    PC_sig(&context) = backing + pg;
    assert(!service(0x3d800004, &fault) && !gets_neon && !sets_neon); // unreadable instruction
    reset();
    mc.__ns = regs;
    assert(service(0x3d800004, NULL) && !gets_neon && !sets_neon); // kernel signal context
    assert(!memcmp((void *)backing, &regs.__v[4], 16));
    reset();
    assert(x18(0x3d800244) && gets_neon == 1 && !sets_neon);
    assert(!memcmp((void *)backing, &regs.__v[4], 16));
    reset();
    write_error = 1;
    assert(!x18(0x3dc00244) && gets_neon == 1 && sets_neon == 1);
    reset();
    assert(x18(0x3dc00244) && gets_neon == 1 && sets_neon == 1);
    assert(!memcmp((void *)backing, &regs.__v[4], 16));
    assert(!munmap((void *)backing, pg * 2));
    puts("PASS scalar, SIMD, pair writeback, x18, guest fallback, failure and signal contexts");
    return 0;
}
