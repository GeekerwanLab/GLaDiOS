/* SPDX-License-Identifier: GPL-3.0-only */
#include <assert.h>
#include <stdio.h>
#define DXMT_NATIVE 1
#include "winemetal.h"
#include "DeckHDRBridge.h"

typedef int HRESULT;
typedef unsigned UINT, DXGI_COLOR_SPACE_TYPE, DXGI_HDR_METADATA_TYPE;
#define STDMETHODCALLTYPE
enum {
    S_OK = 0, E_INVALIDARG = -1, DXGI_ERROR_UNSUPPORTED = -2,
    DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709 = 0, DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 = 12,
    DXGI_SWAP_CHAIN_COLOR_SPACE_SUPPORT_FLAG_PRESENT = 1,
    DXGI_FORMAT_R10G10B10A2_UNORM = 24, DXGI_FORMAT_R8G8B8A8_UNORM = 28,
    DXGI_HDR_METADATA_TYPE_NONE = 0, DXGI_HDR_METADATA_TYPE_HDR10 = 1
};
typedef struct mad_swapchain {
    struct { unsigned Format; } desc;
    obj_handle_t layer;
    int hdr_lock;
    DeckHDRState requested_hdr, applied_hdr;
} IDXGISwapChain4;
static void AcquireSRWLockExclusive(int *lock) { assert(!*lock); *lock = 1; }
static void ReleaseSRWLockExclusive(int *lock) { assert(*lock); *lock = 0; }

static int enabled;
static struct madeira_ctl_args last;
void MadeiraCtl(struct madeira_ctl_args *args)
{
    assert(args->op == DeckHDRControl);
    last = *args;
    args->ret = enabled;
}

#include "Swapchain.h"

int main(void)
{
    const unsigned pq = DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020;
    const unsigned sdr = DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709;
    IDXGISwapChain4 swap = {.layer = UINT64_C(0x100000002)};
    UINT support = 77;
    swap.desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    enabled = 1;
    assert(swap_CheckColorSpaceSupport(&swap, pq, NULL) == E_INVALIDARG);
    assert(!swap_CheckColorSpaceSupport(&swap, pq, &support) && !support);
    assert(swap_SetColorSpace1(&swap, pq) == E_INVALIDARG);
    assert(!swap_CheckColorSpaceSupport(&swap, sdr, &support) && support == 1);
    swap.desc.Format = DXGI_FORMAT_R10G10B10A2_UNORM;
    enabled = 0;
    assert(!swap_CheckColorSpaceSupport(&swap, pq, &support) && !support);
    assert(last.ptr == swap.layer && last.len == DeckHDRQuery);
    assert(swap_SetColorSpace1(&swap, pq) == E_INVALIDARG);
    enabled = 1;
    assert(!swap_CheckColorSpaceSupport(&swap, pq, &support) && support == 1);
    DeckHDR10 meta = {.maxNits = 1000, .maxCLL = 800, .maxFALL = 250};
    assert(swap_SetHDRMetaData(&swap, 2, sizeof(meta), &meta) == DXGI_ERROR_UNSUPPORTED);
    assert(swap_SetHDRMetaData(&swap, 1, 4, &meta) == E_INVALIDARG);
    assert(swap_SetHDRMetaData(&swap, 1, sizeof(meta), NULL) == E_INVALIDARG);
    assert(swap_SetHDRMetaData(&swap, 0, sizeof(meta), NULL) == E_INVALIDARG);
    assert(!swap_SetHDRMetaData(&swap, 1, sizeof(meta), &meta));
    assert(!mad_swap_hdr(&swap).pq);
    assert(!swap_SetColorSpace1(&swap, pq));
    DeckHDRState queued = mad_swap_hdr(&swap);
    assert(queued.pq && queued.hasMetadata);
    meta.maxNits = 4000;
    assert(!swap_SetHDRMetaData(&swap, 1, sizeof(meta), &meta));
    assert(queued.metadata.maxNits == 1000 && mad_swap_hdr(&swap).metadata.maxNits == 4000);
    enabled = 0;
    mad_swap_apply_hdr(&swap, &queued);
    assert(!swap.applied_hdr.pq);
    enabled = 1;
    mad_swap_apply_hdr(&swap, &queued);
    assert(deck_hdr_same(&swap.applied_hdr, &queued));
    assert(last.len == DeckHDRPQWithMetadata && !memcmp(last.name, &queued.metadata, sizeof(meta)));
    assert(!swap_SetHDRMetaData(&swap, 0, 0, NULL));
    assert(mad_swap_hdr(&swap).pq && !mad_swap_hdr(&swap).hasMetadata);
    assert(!swap_SetColorSpace1(&swap, sdr));
    assert(!mad_swap_hdr(&swap).pq && !swap.hdr_lock);
    puts("D3D12 color negotiation, queued HDR10 metadata and SDR restore passed");
    return 0;
}
