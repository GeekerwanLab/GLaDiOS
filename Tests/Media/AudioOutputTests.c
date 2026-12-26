/* SPDX-License-Identifier: GPL-3.0-only
 * Exercise the actual iOS render callback on the host. RemoteIO is never
 * opened. Only the offline Spatial Mixer processes the in-memory buffers. */
#include <assert.h>
#include <AudioToolbox/AudioToolbox.h>
#define kAudioUnitSubType_RemoteIO kAudioUnitSubType_DefaultOutput
static int fail_render;
#define AudioUnitRender(...) (fail_render ? kAudio_ParamError : AudioUnitRender(__VA_ARGS__))
#include "DriverProbe.c"
#undef AudioUnitRender

enum { Frames = 1024 };
static float output[Frames * DeckChannels];

static void render(DeckAudioOutput expected, unsigned channels)
{
    AudioBufferList data = {1, {{g_dev.channels, sizeof(output), output}}};
    assert(!ios_audio_render_cb(NULL, NULL, NULL, 0, Frames, &data));
    DeckAudioStatus status = ideck_audio_status();
    assert(status.output == expected && status.inputChannels == channels);
    assert(ideck_audio_output() == expected);
}

int main(void)
{
    /* Two 48 kHz float clients with rear and side 5.1 masks, as observed
     * in Phantom Blade Zero. The first client stays silent. */
    struct ios_stream streams[2] = {0};
    float rings[2][Frames * DeckChannels] = {0};
    float scratch[Frames * DeckChannels];
    assert(!pthread_mutex_init(&g_streams_lock, NULL));
    g_dev.running = 1;
    g_dev.channels = 2;
    g_dev.rate = 48000;
    deck_endpoint_ready = 1;
    render(DeckAudioIdle, 0);
    assert(deck_spatial_open(&deck_mixer, DeckSpeakers, g_dev.rate) == noErr);
    for (int i = 0; i < 2; ++i) {
        struct ios_stream *s = &streams[i];
        s->channels = DeckChannels;
        s->frame_bytes = DeckChannels * sizeof(float);
        s->sample_rate = g_dev.rate;
        s->sample_bits = 32;
        s->is_float = s->mixable = s->started = 1;
        s->buffer_frames = Frames;
        s->ring = (BYTE *)rings[i];
        ios_build_mix_gains(s, i ? 0x60f : 0x3f);
        atomic_store(&g_mix[i], s);
    }
    streams[0].write_pos = Frames;
    streams[1].create_mach = mach_absolute_time();
    streams[1].render_scratch = (BYTE *)scratch;
    streams[1].scratch_frames = Frames;
    assert(!stream_register(&streams[1]));
    stream_handle handle = (stream_handle)(uintptr_t)&streams[1];
    assert(push_frames(handle, Frames, DeckLS));
    render(DeckAudioSpatial, 6);
    assert(deck_spatial_frames == Frames && !deck_fallback_frames);
    assert(streams[0].play_pos == Frames && streams[1].play_pos == Frames);
    madeira_audio_set_paused(1);
    render(DeckAudioIdle, 0);
    madeira_audio_set_paused(0);
    streams[0].started = 0;
    assert(push_frames(handle, Frames, DeckLS));
    assert(streams[1].active_inputs == 1u << DeckLS);
    fail_render = 1;
    render(DeckAudioDownmix, 6);
    assert(deck_spatial_frames == Frames && deck_fallback_frames == Frames);
    assert(deck_render_error == kAudio_ParamError && streams[1].play_pos == 2 * Frames);
    assert(fabsf(output[0] - 0.25f * 0.70710678f) < 1e-5f && !output[1]);
    fail_render = 0;
    assert(push_frames(handle, Frames, DeckCenter));
    assert(streams[1].active_inputs == ((1u << DeckLS) | (1u << DeckCenter)));
    render(DeckAudioSpatial, 6);
    assert(deck_spatial_frames == 2 * Frames && deck_fallback_frames == Frames);
    deck_spatial_close(&deck_mixer);
    assert(push_frames(handle, Frames, DeckLS));
    render(DeckAudioDownmix, 6);
    g_dev.channels = DeckChannels;
    assert(push_frames(handle, Frames, DeckLS));
    render(DeckAudioDiscrete, 6);
    assert(output[DeckLS] == 0.25f);
    stream_unregister(&streams[1]);
    assert(!pthread_mutex_destroy(&g_streams_lock));
    g_dev.channels = 2;
    streams[1].channels = 2;
    streams[1].frame_bytes = 2 * sizeof(float);
    ios_build_mix_gains(&streams[1], 3);
    streams[1].write_pos += Frames;
    render(DeckAudioStereo, 2);
    deck_dispose_locked();
    assert(!deck_spatial_frames && !deck_fallback_frames && !deck_render_error);
    assert(ideck_audio_status().output == DeckAudioIdle);
    puts("Live audio status, dual 5.1 input, spatial render failure and recovery passed");
}
