// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/* Exercise the PE binding path without Metal, a game installation or shaders. */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint64_t UINT64;
typedef uintptr_t obj_handle_t;
enum { MADEIRA_IR_PARAM_TABLE = 1, MADEIRA_IR_RANGE_UAV = 2, MAD_ARG_ALIGN_TABLE = 64,
       DXGI_FORMAT_R32_UINT = 42, DXGI_FORMAT_R8G8B8A8_TYPELESS = 27,
       WMTTextureType2DArray = 3, WMTPixelFormatRGBA8Unorm = 70,
       WMTPixelFormatR32Uint = 53, MAD_SWZ_IDENTITY = 0x05040302 };
struct mad_pso { int is_compute; unsigned cs_len; UINT64 cs_hash; };
struct mad_descriptor { UINT64 gpu_va, texture_view_id, metadata; };
struct mad_heap { UINT64 gpu_address; unsigned count; struct mad_descriptor *cpu; };
struct mad_device { int dummy; };
struct queue { struct mad_device *device; };
struct mad_exec { struct mad_heap *srv; struct queue *q; };
struct mad_xview { unsigned type, pf, lvl0, nlvl, sl0, nsl, swz; };
struct mad_resource {
    struct { unsigned Format; } desc;
    unsigned tex_type, tex_pf, tex_layers, tex_mips;
    UINT64 gpu_resource_id;
    struct mad_device *owner;
    obj_handle_t texture;
    struct mad_xview *xview;
};
struct mad_uavtex { UINT64 id; struct mad_resource *res; unsigned level, sl0, nsl, fmt; };
struct madeira_ir_root_range {
    unsigned range_type, num_descriptors, base_register, register_space, table_offset;
};
struct madeira_ir_root_param { unsigned type, first_range, num_ranges; };
struct mad_rootsig { const struct madeira_ir_root_range *ranges; unsigned nranges; };

static int policy, fail_ring;
static struct mad_descriptor ring[64];
static struct mad_device device;
static struct mad_xview view = {3, 53, 0, 1, 0, 1, MAD_SWZ_IDENTITY};
static struct mad_resource tiles = {{27}, 3, 70, 1, 1, 0x1234, &device, 72, &view};
static struct mad_uavtex uav = {0x6789, &tiles, 0, 0, 1, 42};
static int mad_deep_env_cfg_on(const char *env, const char *cfg, int def, int *cached) {
    assert(!strcmp(env, "MADEIRA_D3D12_MOTION_TILES"));
    assert(!strcmp(cfg, "d3d12-motion-tiles"));
    assert(!def && *cached == -1);
    return policy;
}
static struct mad_resource *mad_texture_of_view(struct mad_device *d, UINT64 id, int *index) {
    if (d != &device || id != 0x6789) return NULL;
    *index = 0;
    return &tiles;
}
static int mad_uavtex_get(UINT64 id, struct mad_uavtex *u) {
    if (id != uav.id) return 0;
    *u = uav;
    return 1;
}
static int exec_ring_alloc_bytes(struct mad_exec *e, size_t n, unsigned align, size_t zero,
                                 obj_handle_t *buf, UINT64 *off, void **cpu, UINT64 *gpu) {
    assert(e && n <= sizeof ring && align == MAD_ARG_ALIGN_TABLE && !zero);
    if (fail_ring) return 0;
    *buf = 12; *off = 128; *gpu = 0x80000; *cpu = ring;
    return 1;
}

#include "../../Runtime/Graphics/DeckMotionTiles.h"

int main(void) {
    struct mad_pso pack = {1, 8756, 0xb62aaff5084678f4ull};
    assert(!deck_motion_shader(&pack));
    policy = 1;
    assert(deck_motion_shader(&pack));
    pack.cs_len = 8908;
    assert(!deck_motion_shader(&pack));
    pack.cs_hash = 0x713cda0f7c617facull;
    assert(deck_motion_shader(&pack));
    pack.cs_hash++;
    assert(!deck_motion_shader(&pack));
    pack.cs_hash--; pack.is_compute = 0;
    assert(!deck_motion_shader(&pack) && !deck_motion_shader(NULL));

    struct mad_descriptor entries[9], original[9];
    for (unsigned i = 0; i < 9; ++i) entries[i] = (struct mad_descriptor){0, i + 1, 0};
    entries[5].texture_view_id = uav.id;
    memcpy(original, entries, sizeof entries);
    struct mad_heap heap = {0x10000, 9, entries};
    struct queue queue = {&device};
    struct mad_exec exec = {&heap, &queue};
    struct madeira_ir_root_range ranges[] = {{0, 2, 0, 1, 5}, {0, 1, 0, 0, 1}, {2, 2, 3, 0, ~0u}};
    struct madeira_ir_root_param p = {1, 0, 3};
    struct mad_rootsig rs = {ranges, 3};
    UINT64 va = heap.gpu_address + 2 * sizeof(*entries);
    assert(deck_motion_table(&exec, &rs, &p, va) == 0x80080);
    assert(!memcmp(original, entries, sizeof entries));
    original[5].texture_view_id = tiles.gpu_resource_id;
    assert(!memcmp(ring, original + 2, 7 * sizeof(*ring)));
    assert(!ring[7].texture_view_id);

    /* Every non-match and allocation failure must preserve the original VA. */
#define UNCHANGED() assert(deck_motion_table(&exec, &rs, &p, va) == va)
    fail_ring = 1; UNCHANGED(); fail_ring = 0;
    va++; UNCHANGED(); va--;
    heap.count--; UNCHANGED(); heap.count++;
    heap.cpu = NULL; UNCHANGED(); heap.cpu = entries;
    tiles.tex_layers++; UNCHANGED(); tiles.tex_layers--;
    tiles.tex_mips++; UNCHANGED(); tiles.tex_mips--;
    tiles.tex_pf++; UNCHANGED(); tiles.tex_pf--;
    tiles.desc.Format++; UNCHANGED(); tiles.desc.Format--;
    tiles.owner = NULL; UNCHANGED(); tiles.owner = &device;
    tiles.texture = 0; UNCHANGED(); tiles.texture = 72;
    uav.id++;
    assert(deck_motion_table(&exec, &rs, &p, va) == 0x80080);
    view.pf++; UNCHANGED(); view.pf--;
    view.sl0++; UNCHANGED(); view.sl0--;
    view.swz++; UNCHANGED(); view.swz--;
    uav.id--;
    uav.fmt--; UNCHANGED(); uav.fmt++;
    uav.level++; UNCHANGED(); uav.level--;
    uav.res = NULL; UNCHANGED(); uav.res = &tiles;
    entries[5].metadata = 1; UNCHANGED(); entries[5].metadata = 0;
    entries[5].texture_view_id++; UNCHANGED(); entries[5].texture_view_id--;
    ranges[2].register_space++; UNCHANGED(); ranges[2].register_space--;
    ranges[2].base_register = 5; UNCHANGED(); ranges[2].base_register = 3;
    ranges[2].num_descriptors = ~0u; UNCHANGED(); ranges[2].num_descriptors = 2;
    ranges[0].table_offset = ~1u; UNCHANGED(); ranges[0].table_offset = 5;
    p.num_ranges++; UNCHANGED(); p.num_ranges--;
    p.first_range = ~0u; UNCHANGED(); p.first_range = 0;
    p.type = 0; UNCHANGED();
    puts("PASS motion tiles: paired shader, exact view, table copy and fallback");
}
