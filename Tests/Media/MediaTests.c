/* SPDX-License-Identifier: GPL-3.0-only */
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include "DeckSpatialMixer.h"
#define DXMT_NATIVE 1
#include "winemetal.h"
#include "DeckHDRBridge.h"

_Static_assert(sizeof(DeckHDR10) == 28, "DXGI_HDR_METADATA_HDR10");
_Static_assert(sizeof(DeckHDR10) == sizeof(struct WMTHDRMetadata), "WineMetal metadata");
_Static_assert(offsetof(DeckHDR10, maxNits) == offsetof(struct WMTHDRMetadata, max_mastering_luminance), "MDCV");
_Static_assert(offsetof(DeckHDR10, maxCLL) == offsetof(struct WMTHDRMetadata, max_content_light_level), "CLLI");

static struct madeira_ctl_args last;
static int available;
void MadeiraCtl(struct madeira_ctl_args *args)
{
    assert(args->op == DeckHDRControl);
    last = *args;
    if (available) args->ret = 1;
}

static void test_hdr(void)
{
    DeckHDR10 meta = {{35400,14600}, {8500,39850}, {6550,2300}, {15635,16450}, 1000,10,2000,500};
    const uint8_t expected[] = {
        0x21,0x34, 0x9b,0xaa, 0x19,0x96, 0x08,0xfc, 0x8a,0x48, 0x39,0x08,
        0x3d,0x13, 0x40,0x42, 0,0x98,0x96,0x80, 0,0,0,10
    };
    uint8_t display[24], light[4];
    assert(deck_hdr_sei(&meta, display, light) == (DeckMDCV | DeckCLLI));
    assert(!memcmp(display, expected, sizeof(expected)));
    assert(!memcmp(light, (uint8_t[]){7,208,1,244}, 4));
    assert(!deck_hdr_sei(NULL, display, light));
    DeckHDR10 invalid = meta;
    invalid.maxNits = UINT32_MAX;
    assert(deck_hdr_sei(&invalid, display, light) == DeckCLLI);
    invalid = meta;
    invalid.maxFALL = 2001;
    assert(deck_hdr_sei(&invalid, display, light) == DeckMDCV);
    invalid.red[0] = 0;
    assert(!deck_hdr_sei(&invalid, display, light));

    const obj_handle_t layer = UINT64_C(0x123456789abcdef0);
    DeckHDRState state = {0};
    assert(!deck_hdr_control(layer, DeckHDRQuery, NULL)); /* older native runtime */
    available = 1;
    assert(deck_hdr_control(layer, DeckHDRQuery, NULL));
    assert(last.ptr == layer && last.len == DeckHDRQuery);
    deck_hdr_set_metadata(&state, &meta); /* game supplies metadata before PQ */
    assert(deck_hdr_submit(layer, &state) && last.len == DeckHDRStandard);
    deck_hdr_set_space(&state, 1);
    DeckHDRState queued = state;
    meta.maxCLL = 2050;
    assert(deck_hdr_same(&state, &queued));
    deck_hdr_set_metadata(&state, &meta);
    assert(!deck_hdr_same(&state, &queued));
    assert(deck_hdr_submit(layer, &queued) && last.len == DeckHDRPQWithMetadata);
    assert(!memcmp(last.name, &queued.metadata, 28) && queued.metadata.maxCLL == 2000);
    deck_hdr_set_metadata(&state, NULL);
    assert(deck_hdr_submit(layer, &state) && last.len == DeckHDRPQ);
    deck_hdr_set_space(&queued, 0);
    assert(!queued.hasMetadata && !queued.metadata.maxCLL);
    assert(deck_hdr_submit(layer, &queued) && last.len == DeckHDRStandard);
}

static void test_routing(void)
{
    DeckSend map[DeckMaxInputs];
    const unsigned masks[] = {0, 0x3f, 0x60f, 3, 0x8000001f};
    for (unsigned m = 0; m < sizeof(masks)/sizeof(masks[0]); ++m) {
        deck_channel_map(map, 6, masks[m]);
        for (int c = 0; c < 6; ++c) {
            float frame[6] = {0};
            deck_send(frame, map[c], 1);
            for (int i = 0; i < 6; ++i) assert(frame[i] == (i == c));
        }
    }
    for (unsigned count = 1; count <= 12; ++count) {
        deck_channel_map(map, count, 0);
        for (unsigned c = 0; c < count; ++c)
            assert(map[c].first < 6 && map[c].second <= 6 && map[c].gain > 0 && map[c].gain <= 1);
    }
    deck_channel_map(map, 8, 0x63f);
    assert(map[4].first == DeckLS && map[5].first == DeckRS);
    assert(map[6].first == DeckLS && map[7].first == DeckRS);
    assert(fabsf(map[4].gain*map[4].gain + map[6].gain*map[6].gain - 1) < 1e-5f);
    deck_channel_map(map, 12, 0x2d63f);
    assert(map[8].first == DeckFL && map[9].first == DeckFR);
    assert(map[10].first == DeckLS && map[11].first == DeckRS);
}

static DeckSpatialMixer mixer;
static void test_mixer(enum DeckRoute route, unsigned rate)
{
    assert(deck_spatial_open(&mixer, route, rate) == noErr);
    assert(mixer.unit);
    double energy[6][2] = {0};
    for (int c = 0; c < DeckChannels; ++c) {
        for (int pass = 0; pass < 16; ++pass) {
            float out[512] = {0};
            memset(mixer.bed, 0, sizeof(mixer.bed));
            if (!pass) mixer.bed[c] = 0.5f;
            assert(!deck_spatial_render(&mixer, out, 256));
            for (int i = 0; i < 512; ++i) {
                assert(isfinite(out[i]));
                energy[c][i % 2] += out[i]*out[i];
            }
        }
        assert(energy[c][0] + energy[c][1] > 1e-5);
    }
    assert(energy[DeckFL][0] > energy[DeckFL][1] && energy[DeckFR][1] > energy[DeckFR][0]);
    assert(energy[DeckLS][0] > energy[DeckLS][1] && energy[DeckRS][1] > energy[DeckRS][0]);
    assert(energy[DeckCenter][0] > 0 && energy[DeckCenter][1] > 0);
    assert(fabs(energy[DeckLFE][0] - 0.158*0.158) < 1e-5);
    assert(fabs(energy[DeckLFE][0] - energy[DeckLFE][1]) < 1e-5);
    deck_spatial_close(&mixer);
    float out[2] = {0.1f, -0.1f};
    memset(mixer.bed, 0, sizeof(mixer.bed));
    mixer.bed[DeckCenter] = 1;
    mixer.bed[DeckLFE] = 0.5f;
    assert(deck_spatial_render(&mixer, out, 1) != noErr);
    assert(fabsf(out[0] - 0.96510678f) < 1e-5f && fabsf(out[1] - 0.76510678f) < 1e-5f);
    assert(deck_spatial_render(&mixer, out, DeckMaxSlice + 1) == kAudio_ParamError);
}

int main(void)
{
    test_hdr();
    test_routing();
    test_mixer(DeckSpeakers, 48000);
    test_mixer(DeckHeadphones, 44100);
    puts("HDR10 metadata, swapchain state, 5.1 routing, Apple Spatial Mixer and fallback passed");
    return 0;
}
