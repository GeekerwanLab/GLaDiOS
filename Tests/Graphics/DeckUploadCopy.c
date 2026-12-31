// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/* Execute the PE's actual record / replay logic with a relocating CPU store
 * and a small fake Metal ring. No device or game assets are required. */
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

typedef uint64_t UINT64;
typedef uintptr_t obj_handle_t;
enum { D3D12_HEAP_TYPE_DEFAULT = 1, D3D12_HEAP_TYPE_UPLOAD = 2,
       D3D12_COMMAND_LIST_TYPE_BUNDLE = 1, MAD_ARG_ALIGN_CBV = 256 };
struct mad_resource { UINT64 size; int heap; void *cpu; };
struct mad_cmd {
    union { struct { struct mad_resource *dst, *src; UINT64 doff, soff, len; unsigned upload; } bb; } u;
};
struct mad_list { uint32_t *cdata; unsigned ncdata, cdcap, type; };
struct mad_exec { struct mad_list *l; };
struct wmtcmd_blit_copy_from_buffer_to_buffer { obj_handle_t src; UINT64 src_offset; };

static int policy, fail_grow, fail_ring;
static unsigned char ring[1024];
static unsigned next = 256;
static int mad_deep_env_cfg_on(const char *env, const char *cfg, int def, int *cached) {
    assert(!strcmp(env, "MADEIRA_D3D12_UPLOAD_LATCH"));
    assert(!strcmp(cfg, "d3d12-upload-latch"));
    assert(!def && *cached == -1);
    return policy;
}
static int mad_grow(void **data, unsigned *cap, unsigned n, size_t bytes) {
    if (fail_grow) return 0;
    void *p = malloc(n * bytes);
    assert(p);
    if (*cap) memcpy(p, *data, *cap * bytes);
    free(*data);
    *data = p;
    *cap = n;
    return 1;
}
static int exec_ring_alloc_bytes(struct mad_exec *e, size_t n, unsigned align, size_t zero,
                                obj_handle_t *buf, UINT64 *off, void **cpu, UINT64 *gpu) {
    assert(e && n == 256 && align == 256 && zero == 0);
    if (fail_ring) return 0;
    assert(next + n <= sizeof ring);
    *buf = 23;
    *off = next;
    *cpu = ring + next;
    *gpu = 0x10000;
    next += n;
    return 1;
}

#include "../../Runtime/Graphics/DeckUploadCopy.h"

int main(void) {
    static unsigned char arena[2u << 20];
    struct mad_resource src = {sizeof arena, D3D12_HEAP_TYPE_UPLOAD, arena};
    struct mad_resource dst = {256, D3D12_HEAP_TYPE_DEFAULT, NULL};
    struct mad_list list = {0};
    struct mad_cmd a = {.u.bb = {&dst, &src, 0, sizeof arena - 256, 256, 0}};
    struct mad_exec e = {&list};
    struct wmtcmd_blit_copy_from_buffer_to_buffer k = {17, 4096};
#define SKIPPED() do { deck_record_upload(&list, &a); assert(!a.u.bb.upload && !list.cdata); } while (0)
    SKIPPED();
    policy = 1;
    src.heap = D3D12_HEAP_TYPE_DEFAULT; SKIPPED(); src.heap = D3D12_HEAP_TYPE_UPLOAD;
    dst.heap = D3D12_HEAP_TYPE_UPLOAD; SKIPPED(); dst.heap = D3D12_HEAP_TYPE_DEFAULT;
    dst.size = 512; SKIPPED(); dst.size = 256;
    src.size = sizeof arena * 2; SKIPPED(); src.size = sizeof arena;
    src.cpu = NULL; SKIPPED(); src.cpu = arena;
    a.u.bb.len = 255; SKIPPED(); a.u.bb.len = 256;
    a.u.bb.doff = 1; SKIPPED(); a.u.bb.doff = 0;
    a.u.bb.soff = UINT64_MAX - 255; SKIPPED();
    a.u.bb.soff = 12; SKIPPED(); a.u.bb.soff = sizeof arena - 256;
    list.type = D3D12_COMMAND_LIST_TYPE_BUNDLE; SKIPPED(); list.type = 0;
    list.ncdata = UINT32_MAX; SKIPPED(); list.ncdata = 0;
    fail_grow = 1; SKIPPED(); fail_grow = 0;
#undef SKIPPED
    memset(arena + a.u.bb.soff, 0x51, 256);
    struct mad_cmd b = a;
    deck_record_upload(&list, &a);
    assert(a.u.bb.upload == 1 && list.ncdata == 64);
    memset(arena + a.u.bb.soff, 0x62, 256);
    deck_record_upload(&list, &b);
    assert(b.u.bb.upload == 65 && list.ncdata == 128);
    memset(arena + a.u.bb.soff, 0xff, 256);
    fail_ring = 1;
    deck_stage_upload(&e, &a, &k);
    assert(k.src == 17 && k.src_offset == 4096);
    fail_ring = 0;
    list.ncdata--;
    deck_stage_upload(&e, &b, &k);
    assert(k.src == 17 && k.src_offset == 4096);
    list.ncdata++;
    deck_stage_upload(&e, &a, &k);
    assert(k.src == 23 && k.src_offset == 256);
    deck_stage_upload(&e, &b, &k);
    assert(k.src_offset == 512);
    deck_stage_upload(&e, &a, &k);
    assert(k.src_offset == 768);
    free(list.cdata);
    for (unsigned i = 0; i < 256; ++i) {
        assert(!ring[i] && ring[i + 256] == 0x51);
        assert(ring[i + 512] == 0x62 && ring[i + 768] == 0x51);
    }
    puts("PASS D3D12 upload recording, replay, reuse and allocation fallback");
}
