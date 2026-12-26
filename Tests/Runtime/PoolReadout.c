// SPDX-License-Identifier: GPL-3.0-only
// Include the production counters extracted from virtual_ios.c by check.sh.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stddef.h>

size_t ios_jit_pool_size_global;
static size_t jit_pool_offset, ios_jit_tail_reserved;
static size_t ios_jit_hole_off, ios_jit_hole_end, ios_jit_hole2_off, ios_jit_hole2_end;
static size_t ios_jit_hole_off_eff, ios_jit_hole_end_eff, ios_pool_big_size;
static int ios_pool_big_taken;
#include "pool_readout.h"

static void check(size_t head, size_t tail, size_t expected, size_t capacity)
{
    unsigned long long used = 0, total = 0;
    jit_pool_offset = head;
    ios_jit_tail_reserved = tail;
    madeira_hud_jit_pool(&used, &total);
    assert(used == expected && total == capacity && used <= total);
}

int main(void)
{
    check(0, 0, 0, 0);
    ios_jit_pool_size_global = 280;
    check(40, 120, 160, 280);
    check(SIZE_MAX, 1, 280, 280);

    // mini. Address span 316, actual segments 28 + 252, 36 in between.
    ios_jit_pool_size_global = 316;
    ios_jit_hole_off = ios_jit_hole_off_eff = 28;
    ios_jit_hole_end = ios_jit_hole_end_eff = 64;
    check(0, 0, 0, 280);
    check(28, 252, 280, 280);
    check(23, 230, 253, 280);
    check(80, 0, 44, 280);
    check(192, 123, 279, 280);
    check(192, 125, 280, 280);
    check(10, 292, 266, 280);

    // An additional run between two gaps. Holes crossed by each cursor.
    ios_jit_pool_size_global = 328;
    ios_jit_hole2_off = 140;
    ios_jit_hole2_end = 152;
    check(23, 28, 51, 280);
    check(70, 30, 64, 280);
    check(70, 204, 226, 280);
    check(162, 118, 232, 280);
    check(0, 320, 272, 280);

    // The big-image slot is mapped and only counts as used while reserved.
    ios_jit_hole2_off = ios_jit_hole2_end = 0;
    ios_jit_pool_size_global = 316;
    ios_pool_big_size = 64;
    ios_jit_hole_end_eff = 128;
    check(4, 20, 24, 280);
    check(140, 20, 60, 280);
    ios_pool_big_taken = 1;
    check(4, 20, 88, 280);
    check(140, 20, 124, 280);
    puts("JIT HUD: single, split, three regions and image slot passed");
    return 0;
}
