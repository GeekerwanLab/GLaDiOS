// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Let Clang choose its own unrolling and inlining for the Windows x64 ABI.
#ifdef ENCODE
#include <string.h>
#define STB_DXT_STATIC
#define STB_DXT_IMPLEMENTATION
#define STBD_FABS(x) __builtin_fabs(x)
#include <stb_dxt.h>
#else
#define BCDEC_STATIC
#define BCDEC_IMPLEMENTATION
#include <bcdec.h>
#endif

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
        unsigned *dst = output + (k & 1023) * 16;
#ifdef ENCODE
        // The compressor reads up to 16 four-byte pixels.
        unsigned char *pixels = (unsigned char *)(input + ((state >> 13) & 1023) * 16);
        unsigned char *block = (unsigned char *)dst;
        switch (ENCODE) {
            case 0: stb__CompressAlphaBlock(block, pixels + 3, 4); break;
            case 1: stb_compress_bc4_block(block, pixels); break;
            case 2: stb_compress_bc5_block(block, pixels); break;
            case 3: stb_compress_dxt_block(block, pixels, 0, STB_DXT_NORMAL); break;
            case 4: stb_compress_dxt_block(block, pixels, 1, STB_DXT_NORMAL); break;
            case 5: stb_compress_dxt_block(block, pixels, 0, STB_DXT_HIGHQUAL); break;
            case 6: stb_compress_dxt_block(block, pixels, 1, STB_DXT_HIGHQUAL); break;
        }
#else
        const unsigned *src = input + ((state >> 13) & 4095) * 4;
        DECODE(src, dst, 16);
#endif
    }
#ifndef HOST
    // Exit only to the harness's syscall handler. No OS imports.
    __asm__ volatile("syscall" :: "a"(60), "D"(0) : "rcx", "r11", "memory");
    __builtin_unreachable();
#endif
}
