// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/* GLaDiOS D3D12 command recording, included before exec_copy.
 *
 * KCD II streams two full 256-byte constant buffers from a mapped 2 MiB
 * upload arena. One source changes between CopyBufferRegion and replay
 * (blue hair), the other between replay and the GPU read (dark terrain).
 * A replay-time copy alone misses the first window. Recording early can
 * change the meaning of later CPU writes, so require an explicit policy
 * and the observed transfer shape. Never snapshot GPU-written sources.
 */
#ifndef DECK_UPLOAD_COPY_H
#define DECK_UPLOAD_COPY_H

static inline void deck_record_upload(struct mad_list *l, struct mad_cmd *c) {
    static int enabled = -1;
    const struct mad_resource *src = c->u.bb.src, *dst = c->u.bb.dst;
    const unsigned words = 256u / sizeof(*l->cdata);
    if (c->u.bb.len != 256 || c->u.bb.doff || (c->u.bb.soff & 255) ||
        dst->size != 256 || dst->heap != D3D12_HEAP_TYPE_DEFAULT ||
        src->heap != D3D12_HEAP_TYPE_UPLOAD || !src->cpu ||
        src->size != (2u << 20) || c->u.bb.soff > src->size - 256 ||
        l->type == D3D12_COMMAND_LIST_TYPE_BUNDLE ||
        !mad_deep_env_cfg_on("MADEIRA_D3D12_UPLOAD_LATCH", "d3d12-upload-latch", 0, &enabled))
        return;

    /* cdata is owned by the recording, including detached execution snapshots.
     * A one-based word index survives array growth. Zero keeps the normal blit.
     * Bound the extra storage even if an application records a very long list. */
    if (l->ncdata > (1u << 20) - words ||
        !mad_grow((void **)&l->cdata, &l->cdcap, l->ncdata + words, sizeof(*l->cdata)))
        return;
    memcpy(l->cdata + l->ncdata, (const unsigned char *)src->cpu + c->u.bb.soff, 256);
    c->u.bb.upload = l->ncdata + 1;
    l->ncdata += words;
}

static inline void deck_stage_upload(struct mad_exec *e, const struct mad_cmd *c,
                                     struct wmtcmd_blit_copy_from_buffer_to_buffer *copy) {
    unsigned at = c->u.bb.upload - 1;
    struct mad_list *l = e->l;
    obj_handle_t buf;
    UINT64 off, gpu;
    void *cpu;
    if (at >= l->ncdata || l->ncdata - at < 256u / sizeof(*l->cdata) ||
        !exec_ring_alloc_bytes(e, 256, MAD_ARG_ALIGN_CBV, 0, &buf, &off, &cpu, &gpu))
        return;
    /* The list can be reset while Metal still reads the copy. The submission
     * ring already retires storage with the GPU, just like WriteBufferImmediate. */
    memcpy(cpu, l->cdata + at, 256);
    copy->src = buf;
    copy->src_offset = off;
}
#endif
