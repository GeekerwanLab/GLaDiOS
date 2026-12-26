// SPDX-License-Identifier: GPL-3.0-only
// Compile DXMT's restored color methods against a capture-only presenter.
#include <cassert>
#include <cstdio>
#include <mutex>
#define DXMT_NATIVE 1
#include "winemetal.h"
#include "DeckHDRBridge.h"

using UINT = unsigned;
using HRESULT = int;
using DXGI_COLOR_SPACE_TYPE = unsigned;
using DXGI_HDR_METADATA_TYPE = unsigned;
using d3d11_device_mutex = std::mutex;
#define STDMETHODCALLTYPE
enum {
    S_OK = 0, E_INVALIDARG = -1, DXGI_ERROR_UNSUPPORTED = -2,
    DXGI_SWAP_CHAIN_COLOR_SPACE_SUPPORT_FLAG_PRESENT = 1,
    DXGI_FORMAT_R10G10B10A2_UNORM = 24, DXGI_FORMAT_R8G8B8A8_UNORM = 28,
    DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709 = 0, DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709 = 1,
    DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020 = 12, DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P2020 = 17,
    DXGI_HDR_METADATA_TYPE_NONE = 0, DXGI_HDR_METADATA_TYPE_HDR10 = 1
};

static bool capable;
static constexpr obj_handle_t layer = UINT64_C(0x100000002);
void MadeiraCtl(madeira_ctl_args *a) {
    assert(a->op == DeckHDRControl && a->ptr == layer && a->len == DeckHDRQuery);
    a->ret = capable;
}
bool CGColorSpace_checkColorSpaceSupported(WMTColorSpace space) {
    return space != WMTColorSpaceInvalid;
}
struct Config {
    bool forceSDR = false;
    static Config &getInstance() { static Config config; return config; }
    template<class T> T getOption(const char *name, T fallback) const {
        assert(!strcmp(name, "dxgi.forceSDR") && !fallback);
        return forceSDR;
    }
};
struct Swapchain {
    struct { unsigned Format = DXGI_FORMAT_R8G8B8A8_UNORM; } desc_;
    struct { obj_handle_t handle = layer; } layer_weak_;
    struct { d3d11_device_mutex mutex; } device, *device_ = &device;
    struct {
        unsigned waits = 0;
        void WaitUntilGPUIdle() { ++waits; }
    } context, *device_context_ = &context;
    struct {
        WMTColorSpace space = WMTColorSpaceSRGB;
        WMTHDRMetadata data{};
        void changeHDRMetadata(const WMTHDRMetadata *p) { data = p ? *p : WMTHDRMetadata{}; }
        bool changeLayerColorSpace(WMTColorSpace next) {
            bool changed = space != next;
            space = next;
            return changed;
        }
    } output, *presenter = &output;
    DXGI_COLOR_SPACE_TYPE colorspace_ = DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709;
    bool LayerSupportEDR() const { return capable; }
    #include "D3D11Swapchain.inc"
};

int main() {
    Swapchain s;
    constexpr auto pq = DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020;
    constexpr auto sdr = DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709;
    UINT support = 77;
    capable = true;
    assert(s.CheckColorSpaceSupport(pq, nullptr) == E_INVALIDARG);
    assert(s.CheckColorSpaceSupport(pq, &support) == S_OK && !support);
    assert(s.SetColorSpace1(pq) == E_INVALIDARG && s.colorspace_ == sdr);
    s.desc_.Format = DXGI_FORMAT_R10G10B10A2_UNORM;
    capable = false;
    assert(s.SetColorSpace1(pq) == E_INVALIDARG);
    capable = true;
    Config::getInstance().forceSDR = true;
    assert(s.SetColorSpace1(pq) == E_INVALIDARG);
    Config::getInstance().forceSDR = false;
    assert(s.CheckColorSpaceSupport(pq, &support) == S_OK && support == 1);
    DeckHDR10 meta{};
    meta.maxNits = 1200;
    meta.maxCLL = 970;
    assert(s.SetHDRMetaData(1, sizeof(meta), &meta) == S_OK);
    assert(s.output.space == WMTColorSpaceSRGB && !s.context.waits);
    assert(s.SetColorSpace1(pq) == S_OK && s.output.space == WMTColorSpaceHDR_PQ);
    assert(s.SetColorSpace1(pq) == S_OK && s.context.waits == 1);
    assert(s.SetHDRMetaData(1, 4, &meta) == E_INVALIDARG);
    assert(s.SetHDRMetaData(1, sizeof(meta), nullptr) == E_INVALIDARG);
    assert(s.SetHDRMetaData(2, sizeof(meta), &meta) == DXGI_ERROR_UNSUPPORTED);
    assert(s.SetHDRMetaData(0, 1, nullptr) == E_INVALIDARG);
    assert(s.output.data.max_mastering_luminance == 1200 && s.output.data.max_content_light_level == 970);
    assert(s.SetHDRMetaData(0, 0, nullptr) == S_OK && !s.output.data.max_content_light_level);
    assert(s.SetHDRMetaData(1, sizeof(meta), &meta) == S_OK);
    assert(s.SetColorSpace1(sdr) == S_OK && s.output.space == WMTColorSpaceSRGB);
    assert(!s.output.data.max_mastering_luminance && s.context.waits == 2);
    assert(s.SetColorSpace1(DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P2020) == S_OK);
    assert(s.output.space == WMTColorSpaceBT2020);
    puts("D3D11 PQ negotiation, format checks, metadata and SDR restore passed");
}
