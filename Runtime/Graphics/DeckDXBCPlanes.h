// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/* The SM5 backend binds one descriptor per range. A set of video planes
 * sampled with constant indices can instead use one range per plane. This
 * is a private input to SM50Initialize. The application owns the original.
 * Keep the input and output signatures, register numbers and all math.
 * Accept only stripped ps_5_1 programs with one t and one s range in space
 * zero. A variable index, a different resource instruction or reflection
 * metadata must go through the original converter. */
#ifndef DECK_DXBC_PLANES_H
#define DECK_DXBC_PLANES_H
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static int deck_plane_operand(uint32_t token, unsigned type, unsigned dimensions) {
    /* No extension, relative operands or 64-bit indices. */
    return token >> 12 == (dimensions << 8 | type);
}

static uint32_t *deck_dxbc_planes(const void *blob, size_t bytes, size_t *result_bytes) {
    enum { add = 0, mad = 50, mov = 54, mul = 56, ret = 62, sample = 69,
           resource = 88, sampler = 90, input_ps = 98, output = 101,
           temps = 104, global_flags = 106 };
    enum { max_planes = 3, extra = (max_planes - 1) * (6 + 7) };
    static const uint32_t chunks[] = { 0x4e475349, 0x4e47534f, 0x58454853 }; /* ISGN OSGN SHEX */
    uint32_t header[11], *copy, *code;
    size_t pos, words, base;
    unsigned planes = 0, declarations = 0, sampled = 0;
    int terminated = 0;
    if (!blob || !result_bytes || bytes < sizeof header || bytes > 4096 || (bytes & 3)) return NULL;
    memcpy(header, blob, sizeof header);
    if (header[0] != 0x43425844 || header[5] != 1 || header[6] != bytes || header[7] != 3)
        return NULL;
    copy = malloc(bytes + extra * 4);
    if (!copy) return NULL;
    memcpy(copy, blob, bytes);
    pos = sizeof header / 4;
    for (unsigned i = 0; i < 3; ++i) {
        if (header[8 + i] != pos * 4 || pos + 2 > bytes / 4 || copy[pos] != chunks[i] ||
            (copy[pos + 1] & 3) || copy[pos + 1] > bytes - (pos + 2) * 4) goto refuse;
        pos += 2 + copy[pos + 1] / 4;
    }
    base = header[10] / 4 + 2;
    words = pos - base;
    code = copy + base;
    if (pos != bytes / 4 || words < 3 || code[0] != 0x51 || code[1] != words) goto refuse;
    for (pos = 2; pos < words;) {
        uint32_t *p = code + pos;
        unsigned op = p[0] & 0x7ff, n = (p[0] >> 24) & 127;
        if (!n || n > words - pos || (p[0] >> 31)) goto refuse;
        switch (op) {
        case sampler:
        case resource: {
            unsigned bit = op == sampler ? 1 : 2;
            if (n != (op == sampler ? 6 : 7) || (declarations & bit) ||
                !deck_plane_operand(p[1], op == sampler ? 6 : 7, 3) ||
                p[2] || p[3] || p[4] < 1 || p[4] >= max_planes || p[n - 1]) goto refuse;
            if (planes && planes != p[4] + 1) goto refuse;
            planes = p[4] + 1;
            declarations |= bit;
            unsigned growth = n * (planes - 1);
            memmove(p + n + growth, p + n, (words - pos - n) * 4);
            for (unsigned i = 0; i < planes; ++i) {
                uint32_t *decl = p + i * n;
                if (i) memcpy(decl, p, n * 4);
                decl[2] = decl[3] = decl[4] = i; /* range ID, lower, upper */
            }
            words += growth;
            n += growth;
            break;
        }
        case sample:
            if (declarations != 3 || n != 11 ||
                !deck_plane_operand(p[1], 0, 1) || !deck_plane_operand(p[3], 1, 1) ||
                !deck_plane_operand(p[5], 7, 2) || !deck_plane_operand(p[8], 6, 2) ||
                p[6] || p[9] || p[7] >= planes || p[10] != p[7]) goto refuse;
            /* The second index is the absolute register. Keep it unchanged. */
            p[6] = p[7];
            p[9] = p[10];
            sampled |= 1u << p[7];
            break;
        case add: case mul: if (n < 7) goto refuse; break;
        case mad: if (n < 9) goto refuse; break;
        case mov: if (n < 5) goto refuse; break;
        case input_ps: case output: if (n != 3) goto refuse; break;
        case temps: if (n != 2) goto refuse; break;
        case global_flags: if (n != 1) goto refuse; break;
        case ret:
            if (p[0] != (1u << 24 | ret) || pos + 1 != words) goto refuse;
            terminated = 1;
            break;
        default: goto refuse;
        }
        pos += n;
    }
    if (!terminated || !planes || sampled != (1u << planes) - 1)
        goto refuse;
    /* No serialized output. AirConv keys its cache on the full byte span. */
    memset(copy + 1, 0, 16);
    code[1] = (uint32_t)words;
    code[-1] = (uint32_t)(words * 4);
    *result_bytes = copy[6] = (uint32_t)((base + words) * 4);
    return copy;
refuse:
    free(copy);
    return NULL;
}
#endif
