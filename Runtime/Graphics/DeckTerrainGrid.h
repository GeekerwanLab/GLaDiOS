// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#ifndef DECK_TERRAIN_GRID_H
#define DECK_TERRAIN_GRID_H

/* The Witcher 3 5.02 uses four patch origins per terrain instance. On A17
 * the one-control-point emulation leaves rectangular holes in this pass.
 * Only try the extra near-field grid for the measured layout and pass.
 * The LOD seam pass and the four-control-point pipelines are different. */
static int deck_terrain_pipeline(const D3D12_GRAPHICS_PIPELINE_STATE_DESC *desc,
                                 const struct madeira_ir_input_layout *layout) {
    const struct madeira_ir_input_element *el = layout->el;
    const int base = desc->HS.BytecodeLength == 9552 && desc->PS.BytecodeLength == 10992;
    const int seam = desc->HS.BytecodeLength == 9536 && desc->PS.BytecodeLength == 11064;
    return (base || seam) && desc->VS.BytecodeLength == 2208 &&
           desc->DS.BytecodeLength == 4836 && !desc->GS.BytecodeLength &&
           desc->NumRenderTargets == 4 && desc->RTVFormats[0] == DXGI_FORMAT_R8G8B8A8_UNORM &&
           desc->DSVFormat == DXGI_FORMAT_D32_FLOAT_S8X24_UINT && layout->n == 3 &&
           el[0].format == DXGI_FORMAT_R32G32_FLOAT && !el[0].slot && !el[0].offset && !el[0].per_instance &&
           el[1].format == DXGI_FORMAT_R32_FLOAT && el[1].slot == 1 && !el[1].offset && el[1].per_instance &&
           el[2].format == DXGI_FORMAT_R32G32B32_FLOAT && el[2].slot == 1 && el[2].offset == 4 && el[2].per_instance
           ? (base ? 1 : 2) : 0;
}

/* On the measured Low preset the hull stage receives a 48-byte block
 * in a 256-byte constant buffer. Remember only this specific upload,
 * keyed by resource creation serial. Invalidate on a later write.
 * A cache miss always keeps the game's own table. */
static void deck_terrain_record(struct mad_device *d, const struct mad_cmd *c) {
    const struct mad_resource *dst = c->u.bb.dst, *src = c->u.bb.src;
    if (!d->deck_grid || !dst || dst->size != 256 || dst->heap != D3D12_HEAP_TYPE_DEFAULT ||
        !dst->serial || dst->owner != d) return;

    float values[12];
    int matched = 0;
    if (src && src->heap == D3D12_HEAP_TYPE_UPLOAD && src->cpu && !c->u.bb.doff &&
        c->u.bb.len == sizeof values && src->size >= sizeof values &&
        c->u.bb.soff <= src->size - sizeof values) {
        memcpy(values, (const unsigned char *)src->cpu + c->u.bb.soff, sizeof values);
        matched = values[3] == 6.f && values[6] == .3662109375f && values[7] == 2.f &&
                  values[8] == 4.f && values[9] == 8.f && values[10] == 11.71875f;
    }
    AcquireSRWLockExclusive(&d->deck_grid_lock);
    if (matched) {
        memcpy(d->deck_grid_data, values, sizeof values);
        d->deck_grid_serial = dst->serial;
    } else if (dst->serial == d->deck_grid_serial) {
        d->deck_grid_serial = 0;
    }
    ReleaseSRWLockExclusive(&d->deck_grid_lock);
}

/* Clone the hull-only descriptor table. Reduce the two tolerances in
 * the private CBV, leaving domain, pixel and all unrelated passes alone. */
static UINT64 deck_terrain_table(struct mad_exec *e) {
    const struct mad_rootsig *rs = e->rs;
    const struct mad_heap *h = e->srv;
    struct mad_device *d = e->q->device;
    const struct madeira_ir_root_param *param = &rs->params[27];
    const UINT64 va = e->root[27];
    const UINT stride = sizeof(struct mad_descriptor);
    enum { descriptors = 32, table_bytes = 768, payload = 256 };
    if (!h || !h->cpu || stride != 24 || va < h->gpu_address ||
        (va - h->gpu_address) % stride || (va - h->gpu_address) / stride >= h->count ||
        param->type != MADEIRA_IR_PARAM_TABLE || param->visibility != MADEIRA_IR_VIS_HULL ||
        param->num_ranges != 1 || param->first_range >= rs->nranges) return 0;
    const struct madeira_ir_root_range *range = &rs->ranges[param->first_range];
    const UINT base = (UINT)((va - h->gpu_address) / stride);
    if (range->range_type != MADEIRA_IR_RANGE_CBV || range->base_register ||
        range->num_descriptors != descriptors || h->count - base < descriptors ||
        (range->table_offset && range->table_offset != UINT32_MAX)) return 0;
    const struct mad_descriptor *table = h->cpu + base;
    if (!table[5].gpu_va || table[5].texture_view_id || (UINT)table[5].metadata != payload) return 0;
    UINT64 off = 0, addr = 0;
    struct mad_resource *r = mad_resolve_address(d, table[5].gpu_va, &off);
    if (!r || !r->serial || r->owner != d || off || r->size != payload || r->heap != D3D12_HEAP_TYPE_DEFAULT)
        return 0;

    float data[12];
    AcquireSRWLockShared(&d->deck_grid_lock);
    int valid = r->serial == d->deck_grid_serial;
    if (valid) memcpy(data, d->deck_grid_data, sizeof data);
    ReleaseSRWLockShared(&d->deck_grid_lock);
    if (!valid) return 0;

    const UINT size = table_bytes + payload;
    obj_handle_t buffer = 0;
    void *mapped = NULL;
    if (!exec_ring_alloc_bytes(e, size, MAD_ARG_ALIGN_CBV, size, &buffer, &off, &mapped, &addr) ||
        !mapped || !addr || addr > UINT64_MAX - size || off > UINT64_MAX - size - addr) return 0;
    data[8] = 2.f;
    data[9] = 4.f;
    memcpy(mapped, table, table_bytes);
    memcpy((unsigned char *)mapped + table_bytes, data, sizeof data);
    ((struct mad_descriptor *)mapped)[5].gpu_va = addr + off + table_bytes;
    return addr + off;
}

static void deck_draw_pass(struct mad_exec *, const struct mad_cmd *, UINT64, UINT);

static void deck_terrain_grid(struct mad_exec *e, const struct mad_cmd *c) {
    enum { side = 6, patches = side * side, near_count = 32 };
    const UINT bytes = patches * 2 * sizeof(float);
    obj_handle_t buffer = 0;
    void *mapped = NULL;
    UINT64 offset = 0, base = 0;
    if (exec_ring_alloc_bytes(e, bytes, MAD_ARG_ALIGN_CBV, 0, &buffer, &offset, &mapped, &base) &&
        mapped && base && base <= UINT64_MAX - bytes &&
        offset <= UINT64_MAX - bytes - base) {
        /* Keep the game's instance buffer and resource bindings intact.
         * Slot zero is local to this encoder call. The ring already tracks
         * its lifetime through completion of the GPU command buffer. */
        float *points = mapped;
        for (UINT i = 0; i < patches; i++) {
            points[2 * i] = (i % side) * (1.0f / side);
            points[2 * i + 1] = (i / side) * (1.0f / side);
        }
        struct mad_cmd extra = *c;
        extra.u.draw.vcount = patches;
        extra.u.draw.icount = near_count;
        deck_draw_pass(e, &extra, base + offset, bytes);
    }
}

static void exec_draw(struct mad_exec *e, const struct mad_cmd *c) {
    const struct mad_pso *p = e->pso;
    if (p && p->deck_terrain && p->rps && p->gs_emu == 2 && p->dt.input_cps == 1 &&
        p->dt.max_factor == 16.0f && p->dt.patches_per_tg == 32 && p->dt.mesh_prims == 64 &&
        e->topo == D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST &&
        e->rs && e->rs->nparams == 35 && e->nrt == 4 && e->depth &&
        c->kind == MC_DRAW && c->u.draw.vcount == 4 && !c->u.draw.vstart && !c->u.draw.istart &&
        c->u.draw.icount > (p->deck_terrain == 1 ? 512u : 1u) && c->u.draw.icount <= 2048 &&
        e->vb[0].res && e->vb[0].res->buffer && e->vb[0].stride == 8 && e->vb[0].off == 512 &&
        e->vb[0].res->size == 262144 && e->vb[1].res && e->vb[1].res->buffer && e->vb[1].stride == 16 &&
        !e->vb[1].off && e->vb[1].res->size == 131072) {
        e->deck_grid_table = deck_terrain_table(e);
        if (p->deck_terrain == 1) deck_terrain_grid(e, c);
        deck_draw_pass(e, c, 0, 0);
        e->deck_grid_table = 0;
        return;
    }
    deck_draw_pass(e, c, 0, 0);
}
#endif
