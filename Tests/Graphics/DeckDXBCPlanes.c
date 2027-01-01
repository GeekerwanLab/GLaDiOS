// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#include "../../Runtime/Graphics/DeckDXBCPlanes.h"
#include <assert.h>
#include <stdio.h>

/* Synthetic parser fixtures. Signatures are opaque to the range splitter. */
enum { sampler_pos = 19, texture_pos = 25, sample_pos = 32 };
static size_t fixture(uint32_t *p, unsigned planes) {
    uint32_t header[] = {
        0x43425844, 1, 2, 3, 4, 1, 0, 3, 44, 52, 60,
        0x4e475349, 0, 0x4e47534f, 0, 0x58454853, 0, 0x51, 0
    };
    /* Use the first two words of SHEX for version and size. */
    size_t i = sizeof header / 4;
    const uint32_t sampler[] = { 6u<<24 | 90, 0x306000, 0, 0, planes - 1, 0 };
    const uint32_t texture[] = { 7u<<24 | 3u<<11 | 88, 0x307000, 0, 0, planes - 1, 0x5555, 0 };
    memcpy(p, header, sizeof header);
    memcpy(p+i, sampler, sizeof sampler); i += 6;
    memcpy(p+i, texture, sizeof texture); i += 7;
    for (unsigned j = 0; j < planes; ++j) {
        const uint32_t read_plane[] = {
            11u<<24 | 69, 0x1000f2, j, 0x101e46, 0, 0x207e46, 0, j, 0x206000, 0, j
        };
        memcpy(p+i, read_plane, sizeof read_plane); i += 11;
    }
    p[i++] = 1u<<24 | 62;
    p[6] = (uint32_t)(i * 4);
    p[18] = (uint32_t)(i - 17);
    p[16] = 4 * p[18];
    return i*4;
}

static void reject(const void *p, size_t n) {
    size_t size = 43;
    assert(!deck_dxbc_planes(p, n, &size));
    assert(size == 43);
}

int main(void) {
    uint32_t p[96], backup[96];
    reject(NULL, 0);
    for (unsigned count = 1; count <= 4; ++count) {
        size_t bytes = fixture(p, count);
        if (count == 1 || count == 4) { reject(p, bytes); continue; }
        for (size_t i = 0; i < bytes; ++i) reject(p, i);
        memcpy(backup, p, bytes);
        size_t n = bytes;
        uint32_t *q = deck_dxbc_planes(p, bytes, &n);
        assert(q && q != p && memcmp(p, backup, bytes) == 0);
        assert(n == bytes + 4 * 13 * (count - 1) && q[6] == n);
        assert(q[16] == n - 68 && q[18] * 4 == q[16]);
        for (unsigned j = 0; j < count; ++j) {
            size_t s = sampler_pos + j*6, t = sampler_pos + count*6 + j*7;
            size_t k = sampler_pos + count*13 + j*11;
            assert(q[s] == p[sampler_pos] && q[t] == p[texture_pos]);
            for (unsigned z = 2; z <= 4; ++z) assert(q[s+z] == j && q[t+z] == j);
            assert(q[t+5] == 0x5555 && !q[t+6] && !q[s+5]);
            assert(q[k+6] == j && q[k+7] == j && q[k+9] == j && q[k+10] == j);
        }
        reject(q, n);
        free(q);
        const struct { unsigned where, value; } bad[] = {
            {0,0}, {5,2}, {7,4}, {8,0}, {9,49}, {10,0xffffffff}, {12,0xffffffff},
            {15,0}, {16,0}, {17,0x50}, {18,0},
            {sampler_pos+1,0x706000}, {sampler_pos+2,1}, {sampler_pos+3,1},
            {sampler_pos+4,0xffffffff}, {sampler_pos+5,1}, {texture_pos+4,0},
            {texture_pos+6,1}, {sample_pos,0}, {sample_pos,11u<<24 | 72},
            {sample_pos+5,0x4207000}, {sample_pos+6,1}, {sample_pos+7,count},
            {sample_pos+8,0x8206000}, {sample_pos+9,1}, {sample_pos+10,1},
            {sample_pos+11,11u<<24|88}, {(unsigned)(bytes/4-1), 1u<<24|106}
        };
        for (unsigned b = 0; b < sizeof bad / sizeof bad[0]; ++b) {
            p[bad[b].where] = bad[b].value;
            reject(p, bytes);
            memcpy(p, backup, bytes);
        }
        /* A literal with the same bit pattern as RET is not a terminator. */
        p[bytes/4 - 1] = 2u<<24 | 104;
        p[bytes/4] = 1u<<24 | 62;
        p[6] += 4;
        p[16] += 4;
        p[18]++;
        reject(p, bytes + 4);
    }
    puts("PASS SM5.1 static planes, input ownership, lengths, bounds, dynamic indexing and fallback");
}
