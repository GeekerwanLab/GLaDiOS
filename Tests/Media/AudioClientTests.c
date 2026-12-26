/* SPDX-License-Identifier: GPL-3.0-only
 * Compile the MMDevAPI channel and property functions from the restored
 * runtime. These stubs model only the required Win32 types and driver call. */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { FALSE, TRUE };
enum { eRender, eCapture };
enum { DEVICE_STATE_ACTIVE = 1, WAVE_FORMAT_EXTENSIBLE = 0xfffe, E_FAIL = -1 };
enum { PKEY_AudioEndpoint_PhysicalSpeakers, PKEY_AudioEngine_DeviceFormat, PKEY_AudioEngine_OEMFormat };
enum { VT_UI4 = 19, VT_BLOB = 65, get_mix_format = 16 };
typedef int BOOL, EDataFlow;
typedef const int *REFPROPERTYKEY;
typedef struct { EDataFlow flow; int state, devguid; } MMDevice;
typedef struct { uint16_t wFormatTag, nChannels, wBitsPerSample, cbSize; } WAVEFORMATEX;
typedef struct { WAVEFORMATEX Format; uint32_t dwChannelMask; } WAVEFORMATEXTENSIBLE;
typedef struct {
    int vt;
    uint32_t ulVal;
    struct { void *pBlobData; unsigned cbSize; } blob;
} PROPVARIANT;
struct get_mix_format_params {
    const char *device;
    EDataFlow flow;
    WAVEFORMATEXTENSIBLE *fmt;
    int result;
};
static struct { int module_unixlib; } drvs = {1};
static int channels = 6;
#define FAILED(x) ((x) < 0)
#define IsEqualPropertyKey(a, b) ((a) == (b))
#define PropVariantInit(pv) memset((pv), 0, sizeof(*(pv)))
#define CoTaskMemAlloc malloc
static int get_device_name_from_guid(int *id, char **name, EDataFlow *flow)
{
    *name = strdup("GLaDiOS");
    *flow = eRender;
    return TRUE;
}
static void wine_unix_call(int function, struct get_mix_format_params *params)
{
    assert(function == get_mix_format && params->flow == eRender);
    if (!channels) return;
    params->result = 0;
    params->fmt->Format = (WAVEFORMATEX){WAVE_FORMAT_EXTENSIBLE, channels, 32,
        sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX)};
    params->fmt->dwChannelMask = channels == 6 ? 0x60f : 3;
}

#include "AudioClient.h"

int main(void)
{
    WAVEFORMATEX stereo = {.nChannels = 2, .wBitsPerSample = 16};
    WAVEFORMATEX surround = {.nChannels = 6, .wBitsPerSample = 32};
    assert(ideck_channels_match(eRender, &stereo, &surround));
    stereo.wBitsPerSample = 32;
    assert(ideck_channels_match(eRender, &stereo, &surround));
    assert(ideck_channels_match(eRender, &surround, &surround));
    assert(!ideck_channels_match(eRender, &surround, &stereo));
    assert(!ideck_channels_match(eCapture, &stereo, &surround));
    stereo.wBitsPerSample = 24;
    assert(!ideck_channels_match(eRender, &stereo, &surround));

    MMDevice dev = {eRender, DEVICE_STATE_ACTIVE, 1};
    PROPVARIANT pv = {0};
    const int speakers = PKEY_AudioEndpoint_PhysicalSpeakers, other = 99;
    assert(!ideck_route_property(&dev, &other, &pv));
    for (int i = 0; i < 3; ++i) {
        channels = i == 1 ? 2 : 6;
        unsigned mask = channels == 2 ? 3 : 0x60f;
        assert(ideck_route_property(&dev, &speakers, &pv));
        assert(pv.vt == VT_UI4 && pv.ulVal == mask);
        for (int key = PKEY_AudioEngine_DeviceFormat; key <= PKEY_AudioEngine_OEMFormat; ++key) {
            assert(ideck_route_property(&dev, &key, &pv));
            assert(pv.vt == VT_BLOB && pv.blob.cbSize == sizeof(WAVEFORMATEXTENSIBLE));
            WAVEFORMATEXTENSIBLE *fmt = pv.blob.pBlobData;
            assert(fmt->Format.nChannels == channels && fmt->dwChannelMask == mask);
            free(fmt);
        }
    }
    channels = 0;
    assert(!ideck_route_property(&dev, &speakers, &pv));
    channels = 6;
    dev.flow = eCapture;
    assert(!ideck_route_property(&dev, &speakers, &pv));
    puts("MMDevAPI stereo compatibility and live route format properties passed");
    return 0;
}
