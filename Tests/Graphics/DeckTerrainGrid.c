// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef uint32_t UINT;
typedef uint64_t UINT64, obj_handle_t;

enum {
    DXGI_FORMAT_R32G32_FLOAT = 16, DXGI_FORMAT_R32_FLOAT = 41, DXGI_FORMAT_R32G32B32_FLOAT = 6,
    DXGI_FORMAT_R8G8B8A8_UNORM = 28, DXGI_FORMAT_D32_FLOAT_S8X24_UINT = 20,
    D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST = 33, MC_DRAW = 1, MAD_ARG_ALIGN_CBV = 256
};
struct stage { UINT BytecodeLength; };
typedef struct {
    struct stage VS, HS, DS, GS, PS;
    UINT NumRenderTargets, RTVFormats[8], DSVFormat;
} D3D12_GRAPHICS_PIPELINE_STATE_DESC;
struct madeira_ir_input_element { UINT format, slot, offset, per_instance; };
struct madeira_ir_input_layout { UINT n; struct madeira_ir_input_element el[3]; };
typedef unsigned SRWLOCK;
enum { D3D12_HEAP_TYPE_DEFAULT = 1, D3D12_HEAP_TYPE_UPLOAD = 2, MADEIRA_IR_RANGE_CBV = 2,
       MADEIRA_IR_PARAM_TABLE = 8, MADEIRA_IR_VIS_HULL = 3 };
struct mad_device {
    int deck_grid;
    SRWLOCK deck_grid_lock;
    unsigned deck_grid_serial;
    float deck_grid_data[12];
};
struct mad_resource { UINT buffer, size, serial, heap; struct mad_device *owner; const void *cpu; };
struct mad_queue { struct mad_device *device; };
struct mad_descriptor { UINT64 gpu_va, texture_view_id, metadata; };
struct mad_heap { UINT count; UINT64 gpu_address; struct mad_descriptor *cpu; };
struct madeira_ir_root_param { UINT type, visibility, num_ranges, first_range; };
struct madeira_ir_root_range { UINT range_type, base_register, num_descriptors, table_offset; };
struct mad_rootsig {
    UINT nparams, nranges;
    struct madeira_ir_root_param params[35];
    struct madeira_ir_root_range ranges[1];
};
static void AcquireSRWLockExclusive(SRWLOCK *p) { assert(!*p); *p = 1; }
static void ReleaseSRWLockExclusive(SRWLOCK *p) { assert(*p); *p = 0; }
#define AcquireSRWLockShared AcquireSRWLockExclusive
#define ReleaseSRWLockShared ReleaseSRWLockExclusive
static struct mad_resource cb;
static struct mad_resource *mad_resolve_address(struct mad_device *d, UINT64 va, UINT64 *off) {
    assert(d);
    if (va < 4096 || va >= 4352) return NULL;
    *off = va - 4096;
    return &cb;
}
struct mad_pso {
    UINT deck_terrain, rps, gs_emu;
    struct { UINT input_cps, patches_per_tg, mesh_prims; float max_factor; } dt;
};
struct mad_exec {
    struct mad_pso *pso;
    struct mad_rootsig *rs;
    UINT topo, nrt, depth;
    struct { struct mad_resource *res; UINT stride, off; } vb[2];
    struct mad_queue *q;
    const struct mad_heap *srv;
    UINT64 root[35], deck_grid_table;
};
struct mad_cmd { UINT kind; union { struct { UINT vcount, icount, vstart, istart; } draw;
    struct { struct mad_resource *src, *dst; UINT64 soff, doff, len; } bb;
} u; };
static int fail, extra, original, attempts, expect_table;
static _Alignas(256) unsigned char params[1024];
static float grid[128];
static const UINT64 address = UINT64_C(0x100020000);
static int exec_ring_alloc_bytes(struct mad_exec *e, size_t n, unsigned align, size_t zero,
                                 obj_handle_t *buf, UINT64 *offset, void **host, UINT64 *base) {
    assert(e && align == 256);
    if (n == sizeof params) {
        assert(zero == sizeof params);
        memset(params, 0, zero);
    } else {
        assert(n <= sizeof grid && !zero);
        attempts++;
    }
    *buf = 1;
    *offset = fail == 5 ? UINT64_MAX : 256;
    *host = fail == 2 ? NULL : n == sizeof params ? (void *)params : (void *)grid;
    *base = fail == 3 ? 0 : fail == 4 ? UINT64_MAX : address;
    return fail != 1;
}

#include "../../Runtime/Graphics/DeckTerrainGrid.h"

static const struct mad_cmd *source;
static void deck_draw_pass(struct mad_exec *e, const struct mad_cmd *cmd, UINT64 va, UINT bytes) {
    assert(e && !original && e->deck_grid_table == (expect_table ? address + 256 : 0));
    if (!va) {
        assert(!bytes && cmd == source);
        original++;
        return;
    }
    assert(!extra && cmd != source && cmd->kind == MC_DRAW);
    assert(cmd->u.draw.vcount == 36 && cmd->u.draw.icount == 32);
    assert(!cmd->u.draw.vstart && !cmd->u.draw.istart);
    assert(va == address + 256 && bytes == 36 * 2 * sizeof(float));
    for (unsigned i = 0; i < 36; i++) {
        assert(grid[2 * i] == (i % 6) * (1.f / 6));
        assert(grid[2 * i + 1] == (i / 6) * (1.f / 6));
    }
    extra++;
}

static void check(struct mad_exec *e, const struct mad_cmd *cmd, int applicable) {
    struct mad_exec saved = *e;
    struct mad_cmd before = *cmd;
    original = extra = attempts = 0;
    source = cmd;
    exec_draw(e, cmd);
    assert(!memcmp(e, &saved, sizeof saved) && !memcmp(cmd, &before, sizeof before));
    assert(attempts == applicable && original == 1 && extra == (applicable && !fail));
}

static void test_table(struct mad_exec *e) {
    struct mad_device *d = e->q->device;
    d->deck_grid = 1;
    struct mad_descriptor entries[33] = {0};
    struct mad_heap heap = {33, 6000, entries};
    struct mad_rootsig *rs = e->rs;
    rs->nranges = 1;
    rs->params[27] = (struct madeira_ir_root_param){MADEIRA_IR_PARAM_TABLE, MADEIRA_IR_VIS_HULL, 1, 0};
    rs->ranges[0] = (struct madeira_ir_root_range){MADEIRA_IR_RANGE_CBV, 0, 32, UINT32_MAX};
    e->srv = &heap;
    e->root[27] = 6024;
    cb = (struct mad_resource){1, 256, 73, D3D12_HEAP_TYPE_DEFAULT, d, NULL};
    entries[6] = (struct mad_descriptor){4096, 0, 256};
    entries[32].metadata = 512;
    float raw[13] = {-1, 0, 1, 1, 6, 1, 1, .3662109375f, 2, 4, 8, 11.71875f, 0};
    struct mad_resource upload = {1, sizeof raw, 101, D3D12_HEAP_TYPE_UPLOAD, d, raw};
    struct mad_cmd cmd = {.u.bb = {&upload, &cb, 4, 0, 48}};
    d->deck_grid = 0;
    deck_terrain_record(d, &cmd);
    assert(!deck_terrain_table(e));
    d->deck_grid = 1;
    deck_terrain_record(d, &cmd);
    assert(d->deck_grid_serial == cb.serial);
    assert(deck_terrain_table(e) == address + 256);
    const struct mad_descriptor *table = (const struct mad_descriptor *)params;
    for (unsigned i = 0; i < 32; i++) {
        if (i == 5) assert(table[i].gpu_va == address + 1024 && table[i].metadata == 256);
        else assert(!memcmp(table + i, entries + 1 + i, sizeof(*table)));
    }
    assert(entries[6].gpu_va == 4096 && raw[9] == 4 && raw[10] == 8);
    const float *v = (const float *)(params + 768);
    for (unsigned i = 0; i < 64; i++) {
        float value = i >= 12 ? 0 : i == 8 ? 2 : i == 9 ? 4 : raw[i + 1];
        assert(v[i] == value);
    }
    for (fail = 1; fail < 6; fail++) assert(!deck_terrain_table(e));
    fail = 0;
#define INVALID(field, value) do { UINT64 old = field; field = value; assert(!deck_terrain_table(e)); field = old; } while (0)
    INVALID(e->root[27], 6025);
    INVALID(e->root[27], 1);
    INVALID(e->root[27], UINT64_MAX);
    INVALID(heap.count, 32);
    INVALID(rs->params[27].visibility, 0);
    INVALID(rs->params[27].first_range, 1);
    INVALID(rs->ranges[0].base_register, 1);
    INVALID(rs->ranges[0].table_offset, 1);
    INVALID(rs->ranges[0].num_descriptors, 31);
    INVALID(entries[6].gpu_va, 4097);
    INVALID(entries[6].texture_view_id, 1);
    INVALID(entries[6].metadata, 128);
    INVALID(cb.heap, 2);
    INVALID(cb.serial, 74);
    INVALID(cb.size, 512);
#undef INVALID
    struct mad_cmd draw = {MC_DRAW, {{4, 1240, 0, 0}}};
    expect_table = 1;
    check(e, &draw, 1);
    e->pso->deck_terrain = 2;
    draw.u.draw.icount = 291;
    check(e, &draw, 0);
    e->pso->deck_terrain = 1;
    expect_table = 0;
    raw[9] = 3;
    deck_terrain_record(d, &cmd);
    assert(!deck_terrain_table(e));
    raw[9] = 4;
    cmd.u.bb.soff = UINT64_MAX;
    deck_terrain_record(d, &cmd);
    assert(!deck_terrain_table(e));
    cmd.u.bb.soff = 4;
    deck_terrain_record(d, &cmd);
    assert(deck_terrain_table(e));
    cmd.u.bb.len = 8;
    deck_terrain_record(d, &cmd);
    assert(!deck_terrain_table(e));
    e->srv = NULL;
    assert(!d->deck_grid_lock);
}

int main(void) {
    D3D12_GRAPHICS_PIPELINE_STATE_DESC d = {{2208}, {9552}, {4836}, {0}, {10992}, 4, {28}, 20};
    struct madeira_ir_input_layout l = {3, {{16, 0, 0, 0}, {41, 1, 0, 1}, {6, 1, 4, 1}}};
    assert(deck_terrain_pipeline(&d, &l));
    d.PS.BytecodeLength = 11064;
    assert(!deck_terrain_pipeline(&d, &l));
    d.HS.BytecodeLength = 9536;
    assert(deck_terrain_pipeline(&d, &l) == 2);
    d.HS.BytecodeLength = 9552;
    d.PS.BytecodeLength = 10992;
    l.el[2].offset = 8;
    assert(!deck_terrain_pipeline(&d, &l));
    struct mad_pso p = {1, 1, 2, {1, 32, 64, 16.f}};
    struct mad_rootsig rs = {.nparams = 35};
    struct mad_resource a = {.buffer = 1, .size = 262144}, b = {.buffer = 1, .size = 131072};
    struct mad_device device = {0};
    struct mad_queue queue = {&device};
    struct mad_exec e = {.pso = &p, .rs = &rs, .topo = 33, .nrt = 4, .depth = 1,
                         .vb = {{&a, 8, 512}, {&b, 16, 0}}, .q = &queue};
    test_table(&e);
    struct mad_cmd cmd = {MC_DRAW, {{4, 1240, 0, 0}}};
    for (fail = 0; fail < 6; fail++) check(&e, &cmd, 1);
    fail = 0;
    for (UINT n = 0; n < 2050; n++) {
        cmd.u.draw.icount = n;
        check(&e, &cmd, n > 512 && n <= 2048);
    }
    cmd.u.draw.icount = 1240;
#define MISS(field, v) do { UINT keep = field; field = v; check(&e, &cmd, 0); field = keep; } while (0)
    MISS(p.deck_terrain, 0);
    MISS(p.gs_emu, 1);
    MISS(p.dt.input_cps, 4);
    MISS(p.dt.mesh_prims, 32);
    MISS(cmd.kind, 2);
    MISS(cmd.u.draw.vcount, 8);
    MISS(cmd.u.draw.istart, 1);
    MISS(cmd.u.draw.vstart, 1);
    MISS(e.vb[1].off, 16);
    MISS(a.buffer, 0);
    MISS(b.size, 512);
    MISS(e.nrt, 1);
    MISS(e.depth, 0);
    MISS(rs.nparams, 30);
#undef MISS
    e.pso = NULL;
    check(&e, &cmd, 0);
    puts("Terrain grid pass selection, draw preservation and ring fallback passed");
}
