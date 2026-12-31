// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/* KCD II PackVelocitiesCS writes float4 to u4. Its R32_UINT UAV aliases
 * RGBA8_TYPELESS storage that the next pass samples as four UNORM channels.
 * With the integer Metal view, 127/255 in red becomes bytes 00 ff fe 3e,
 * a large velocity even at rest. Keep the original view for integer clears,
 * other shaders and other commands using the same descriptor heap.
 */
#ifndef DECK_MOTION_TILES_H
#define DECK_MOTION_TILES_H

static int deck_motion_shader(const struct mad_pso *p) {
    static int enabled = -1;
    return p && p->is_compute &&
        ((p->cs_len == 8756 && p->cs_hash == 0xb62aaff5084678f4ull) ||
         (p->cs_len == 8908 && p->cs_hash == 0x713cda0f7c617facull)) &&
        mad_deep_env_cfg_on("MADEIRA_D3D12_MOTION_TILES", "d3d12-motion-tiles", 0, &enabled);
}

/* The clear-view cache is bounded. After streaming many textures, an
 * otherwise live view can fall out of it. Resolve a miss from the resource
 * list only for this shader and verify the complete single-slice view. */
static const struct mad_resource *deck_tile_texture(struct mad_device *d, UINT64 id) {
    struct mad_uavtex u;
    if (!id) return NULL;
    if (mad_uavtex_get(id, &u)) {
        if (u.fmt != DXGI_FORMAT_R32_UINT || u.level || u.sl0 || u.nsl != 1) return NULL;
        return u.res;
    }
    int index = -1;
    const struct mad_resource *r = mad_texture_of_view(d, id, &index);
    if (!r || index < 0) return NULL;
    const struct mad_xview *v = &r->xview[index];
    if (v->type != WMTTextureType2DArray || v->pf != WMTPixelFormatR32Uint ||
        v->lvl0 || v->nlvl != 1 || v->sl0 || v->nsl != 1 || v->swz != MAD_SWZ_IDENTITY)
        return NULL;
    return r;
}

static UINT64 deck_motion_table(struct mad_exec *e, const struct mad_rootsig *rs,
                                const struct madeira_ir_root_param *p, UINT64 va) {
    const struct mad_heap *heap = e->srv;
    const struct mad_descriptor *src;
    const struct mad_resource *r;
    unsigned end = 0, next = 0, slot = ~0u;
    UINT64 base, off, gpu;
    obj_handle_t buf;
    void *cpu;
    if (p->type != MADEIRA_IR_PARAM_TABLE || !heap || !heap->cpu ||
        va < heap->gpu_address || (va - heap->gpu_address) % sizeof(*src) ||
        p->first_range > rs->nranges || p->num_ranges > rs->nranges - p->first_range)
        return va;

    /* Find u4, space 0. Clone the complete bounded table, including gaps.
     * APPEND follows the preceding range, not the highest explicit offset. */
    for (unsigned i = 0; i < p->num_ranges; ++i) {
        const struct madeira_ir_root_range *rg = &rs->ranges[p->first_range + i];
        unsigned at = rg->table_offset == ~0u ? next : rg->table_offset;
        if (at >= 64 || !rg->num_descriptors || rg->num_descriptors > 64 - at) return va;
        next = at + rg->num_descriptors;
        if (next > end) end = next;
        if (rg->range_type == MADEIRA_IR_RANGE_UAV && rg->register_space == 0 &&
            rg->base_register <= 4 && 4 - rg->base_register < rg->num_descriptors) {
            if (slot != ~0u) return va;
            slot = at + 4 - rg->base_register;
        }
    }
    base = (va - heap->gpu_address) / sizeof(*src);
    if (slot >= end || base >= heap->count || end > heap->count - base) return va;
    src = heap->cpu + base;
    if (src[slot].gpu_va || src[slot].metadata) return va;
    r = deck_tile_texture(e->q->device, src[slot].texture_view_id);
    if (!r || r->owner != e->q->device || !r->texture ||
        r->desc.Format != DXGI_FORMAT_R8G8B8A8_TYPELESS ||
        r->tex_type != WMTTextureType2DArray || r->tex_pf != WMTPixelFormatRGBA8Unorm ||
        r->tex_layers != 1 || r->tex_mips != 1 || !r->gpu_resource_id ||
        r->gpu_resource_id == src[slot].texture_view_id)
        return va;
    if (!exec_ring_alloc_bytes(e, end * sizeof(*src), MAD_ARG_ALIGN_TABLE, 0,
                               &buf, &off, &cpu, &gpu))
        return va;
    memcpy(cpu, src, end * sizeof(*src));
    ((struct mad_descriptor *)cpu)[slot].texture_view_id = r->gpu_resource_id;
    return gpu + off;
}
#endif
