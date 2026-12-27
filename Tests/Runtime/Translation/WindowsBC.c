// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Let Clang choose its own unrolling and inlining for the Windows x64 ABI.
#define BCDEC_STATIC
#define BCDEC_IMPLEMENTATION
#include <bcdec.h>

typedef __UINT64_TYPE__ u64;
#ifdef HOST
void reference(const unsigned *restrict input, unsigned *restrict output, u64 seed, u64 count)
#else
__attribute__((noreturn))
void guest(const unsigned *restrict input, unsigned *restrict output, u64 seed, u64 count)
#endif
{
    unsigned state = seed;
    for (u64 k = 0; k < count; ++k) {
        state = state * 1664525u + 1013904223u;
        const unsigned *src = input + ((state >> 13) & 4095) * 4;
        unsigned *dst = output + (k & 1023) * 16;
        DECODE(src, dst, 16);
    }
#ifndef HOST
    // Exit only to the harness's syscall handler. No OS imports.
    __asm__ volatile("syscall" :: "a"(60), "D"(0) : "rcx", "r11", "memory");
    __builtin_unreachable();
#endif
}
