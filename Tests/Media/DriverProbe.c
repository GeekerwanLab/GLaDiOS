/* SPDX-License-Identifier: GPL-3.0-only
 * Isolated iOS test target only. Compile the restored driver, including its
 * actual WASAPI ABI, ring, render callback and Audio Units. This test does
 * not load Wine, allocate guest memory, start a Windows timer or use MIDI. */
#include "audio_null_ios.c"
#include "DriverProbe.h"

static uintptr_t guest;
int madeira_audio_request_io_slice(double ms) { return 0; }
unsigned long ios_wow_base(void) { return guest; }
int ios_wow_in_window(const void *p) { return 0; }
NTSTATUS NtSetEvent(HANDLE h, void *s) { return E_FAIL; }
NTSTATUS NtWaitForSingleObject(HANDLE h, uint8_t a, const union _LARGE_INTEGER *t) { return E_FAIL; }
NTSTATUS NtClose(HANDLE h) { return E_FAIL; }
NTSTATUS NtAllocateVirtualMemory(HANDLE p, void **r, UINT_PTR z, UINT_PTR *n, DWORD t, DWORD f) { return E_FAIL; }
NTSTATUS NtFreeVirtualMemory(HANDLE p, void **r, UINT_PTR *n, DWORD t) { return E_FAIL; }
int bcd_midi_init(void) { return 0; }
void bcd_midi_release(void) {}
int bcd_midi_notify_wait(unsigned ms) { return 0; }
int bcd_midi_out_message64(void *a) { return E_FAIL; }
int bcd_midi_out_message32(void *a) { return E_FAIL; }
int bcd_midi_in_message64(void *a) { return E_FAIL; }
int bcd_midi_in_message32(void *a) { return E_FAIL; }
int bcd_midi_aux_message64(void *a) { return E_FAIL; }
int bcd_midi_aux_message32(void *a) { return E_FAIL; }

static int verify_layout(void)
{
    uint32_t storage[10];
    struct get_mix_format_params p = {.flow = eRender, .fmt = storage};
    ios_get_mix_format(&p);
    const struct WAVEFORMATEX_stub *format = p.fmt;
    if (p.result || format->nChannels != 6 || format->nSamplesPerSec != 48000 ||
        format->nBlockAlign != 24 || format->nAvgBytesPerSec != 1152000 ||
        format->wBitsPerSample != 32 || storage[5] != 0x60f || storage[6] != 3) return 0;
    p.flow = eCapture;
    ios_get_mix_format(&p);
    if (p.result || format->nChannels != 2 || storage[5] != 3) return 0;

    /* The 32-bit wrapper must never overwrite the adjacent sentinel. */
    struct {
        uint32_t key[5], variant[4], sentinel;
    } buf = {{0x1da5d803,0x4eddd492,0xc0e0238c,0x0e7feeff,3}, {0}, 0xaabbccdd};
    struct { PTR32 device; EDataFlow flow; PTR32 guid, key; HRESULT result; PTR32 value, buffer, size; }
        wow = {.flow = eRender, .key = 32, .value = 52};
    guest = (uintptr_t)&buf - 32;
    ios_wow64_get_prop_value(&wow);
    guest = 0;
    return !wow.result && buf.variant[0] == 19 && buf.variant[2] == 0x60f && buf.sentinel == 0xaabbccdd;
}

static int push_frames(stream_handle handle, unsigned count, int channel)
{
    BYTE *bytes = NULL;
    struct get_render_buffer_params get = {.stream = handle, .frames = count, .data = &bytes};
    ios_get_render_buffer(&get);
    if (get.result || !bytes) return 0;
    memset(bytes, 0, count * 24);
    if (channel >= 0) ((float *)bytes)[channel] = 0.25f;
    struct release_render_buffer_params put = {.stream = handle, .written_frames = count};
    ios_release_render_buffer(&put);
    return !put.result;
}

static int running_callbacks(void)
{
    uint64_t start = atomic_load(&g_dev.cb_epoch);
    for (int wait = 0; wait < 40; ++wait) {
        usleep(10000);
        if (atomic_load(&g_dev.cb_epoch) >= start + 2) return 1;
    }
    return 0;
}

/* A two-channel game must retain its exact stereo image while the same
 * endpoint also has a six-channel client. RemoteIO is still stopped. */
static int verify_stereo(void)
{
    struct WAVEFORMATEX_stub fmt = {.wFormatTag = 3, .nChannels = 2, .nSamplesPerSec = 48000,
        .nAvgBytesPerSec = 384000, .nBlockAlign = 8, .wBitsPerSample = 32};
    stream_handle handle = 0;
    struct create_stream_params create = {.flow = eRender, .fmt = &fmt, .stream = &handle};
    ios_create_stream(&create);
    if (create.result || !handle) return 0;
    struct ios_stream *stream = stream_from_handle(handle);
    BYTE *bytes = NULL;
    struct get_render_buffer_params get = {.stream = handle, .frames = 256, .data = &bytes};
    ios_get_render_buffer(&get);
    int ok = 0;
    if (!get.result && bytes) {
        float input[512] = {0.25f, -0.125f}, output[512];
        input[511] = 0.375f;
        memcpy(bytes, input, sizeof(input));
        struct release_render_buffer_params put = {.stream = handle, .written_frames = 256};
        ios_release_render_buffer(&put);
        AudioBufferList data = {1, {{2, sizeof(output), output}}};
        stream->started = 1;
        ios_audio_render_cb(NULL, NULL, NULL, 0, 256, &data);
        stream->started = 0;
        DeckAudioStatus status = atomic_load(&deck_output);
        ok = !put.result && !memcmp(input, output, sizeof(input)) &&
             atomic_load(&stream->play_pos) == 256 && status.output == DeckAudioStereo && status.inputChannels == 2;
    }
    struct release_stream_params done = {.stream = handle};
    ios_release_stream(&done);
    return ok;
}

DeckDriverResult deck_probe_driver(void)
{
    DeckDriverResult result = {0};
    enum DeckRoute route = deck_requested_route;
    result.layout = verify_layout();
    if (!result.layout || (route != DeckSpeakers && route != DeckHeadphones)) return result;
    uint32_t storage[10];
    struct get_mix_format_params mix = {.flow = eRender, .fmt = storage};
    ios_get_mix_format(&mix);
    stream_handle handle = 0;
    struct create_stream_params create = {.flow = eRender, .fmt = mix.fmt, .stream = &handle};
    ios_create_stream(&create);
    if (create.result || !handle) return result;
    struct ios_stream *stream = stream_from_handle(handle);
    result.spatial = deck_mixer.unit != NULL;
    result.bypass = verify_stereo();

    /* Offline only. Pulses are read into our own buffer while RemoteIO is
     * stopped. Never play a calibration signal on the user's speakers. */
    stream->started = 1;
    float stereo[512];
    AudioBufferList data = {1, {{2, sizeof(stereo), stereo}}};
    for (int c = 0; c < 6; ++c) {
        if (!push_frames(handle, 2048, c)) break;
        if (c == 0) {
            madeira_audio_set_paused(1);
            ios_audio_render_cb(NULL, NULL, NULL, 0, 256, &data);
            result.pause = !atomic_load(&stream->play_pos);
            madeira_audio_set_paused(0);
        }
        for (int i = 0; i < 8; ++i) {
            ios_audio_render_cb(NULL, NULL, NULL, 0, 256, &data);
            for (int p = 0; p < 512; ++p) result.energy[c][p % 2] += stereo[p] * stereo[p];
        }
    }
    stream->started = 0;
    result.consumed = atomic_load(&stream->play_pos) == 6 * 2048;
    if (result.consumed && push_frames(handle, 2048, -1)) {
        struct stream_handle_params play = {.stream = handle};
        ios_start(&play);
        result.output = running_callbacks() && ideck_audio_output() == DeckAudioSpatial;
        ideck_audio_route(DeckStereo, 0);
        result.stereo = !deck_mixer.unit && deck_mix_channels(eRender) == 2 && running_callbacks() &&
                        ideck_audio_output() == DeckAudioDownmix;
        ideck_audio_route(route, 0);
        result.resume = deck_mixer.unit && running_callbacks() && ideck_audio_output() == DeckAudioSpatial;
        ideck_audio_route(route, 1);
        result.reset = deck_mixer.unit && running_callbacks() && ideck_audio_output() == DeckAudioSpatial;
        ios_stop(&play);
    }
    struct release_stream_params done = {.stream = handle};
    ios_release_stream(&done);
    return result;
}
