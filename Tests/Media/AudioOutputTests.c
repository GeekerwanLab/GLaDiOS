/* SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 GeekerwanLab
 * Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
 *
 * Exercise the actual iOS render callback on the host. RemoteIO is never
 * opened. Only the offline Spatial Mixer processes the in-memory buffers. */
#include <assert.h>
#include <AudioToolbox/AudioToolbox.h>
#include <mach/mach_time.h>
#define kAudioUnitSubType_RemoteIO kAudioUnitSubType_DefaultOutput
static int fail_render;
#define AudioUnitRender(...) (fail_render ? kAudio_ParamError : AudioUnitRender(__VA_ARGS__))
static uint64_t drain_now;
#define mach_absolute_time() (drain_now ? drain_now : (mach_absolute_time)())
#include "DriverProbe.c"
#undef mach_absolute_time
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

static void mono_stream(struct ios_stream *s, float *ring, unsigned capacity, unsigned rate)
{
    s->channels = 1;
    s->frame_bytes = sizeof(float);
    s->sample_bits = 32;
    s->sample_rate = rate;
    s->is_float = s->mixable = s->started = 1;
    s->buffer_frames = capacity;
    s->ring = (BYTE *)ring;
    ios_build_mix_gains(s, 4);
}

static void check_slices(unsigned rate, unsigned device, unsigned frames, unsigned slice)
{
    enum { Capacity = 48001 };
    static float ring[Capacity], whole[2 * Capacity];
    float part[2 * 128];
    struct ios_stream a = {0}, b = {0};
    assert(slice && slice <= 128 && frames <= Capacity);
    /* Start just before a wrap, beyond a 32-bit frame counter. */
    uint64_t start = (uint64_t)Capacity * 100000 - 3;
    for (unsigned i = 0; i < Capacity; ++i) ring[i] = (i + 1) / 65536.0f;
    mono_stream(&a, ring, Capacity, rate);
    mono_stream(&b, ring, Capacity, rate);
    a.play_pos = b.play_pos = start;
    a.write_pos = b.write_pos = start + Capacity;
    memset(whole, 0, sizeof(whole));
    ios_mix_stream(&a, whole, frames, 2, device);
    for (unsigned i = 0; i < frames; i += slice) {
        unsigned n = frames - i < slice ? frames - i : slice;
        memset(part, 0, sizeof(part));
        ios_mix_stream(&b, part, n, 2, device);
        assert(b.play_pos == start + (uint64_t)(i + n) * rate / device);
        assert(!memcmp(part, whole + 2 * i, 2 * n * sizeof(float)));
        for (unsigned j = 0; j < n; ++j) {
            uint64_t index = start + (uint64_t)(i + j) * rate / device;
            assert(part[2 * j] == ring[index % Capacity] && part[2 * j + 1] == part[2 * j]);
        }
    }
    assert(a.play_pos == b.play_pos && !a.st_short_cbs && !b.st_short_cbs);
}

/* Ordinary underruns insert silence without stretching the samples on
 * either side. At 44.1 -> 48 kHz, 147 source frames still make 160
 * non-silent frames even when each refill supplies a single frame. */
static void check_rate_refills(void)
{
    struct ios_stream s = {0};
    float ring[] = {0.125f, 0.25f, 0.375f, 0.5f};
    unsigned played = 0;
    mono_stream(&s, ring, 4, 44100);
    for (unsigned i = 0; i < 147; ++i) {
        float out[6] = {0};
        s.write_pos = i + 1;
        ios_mix_stream(&s, out, 3, 2, 48000);
        assert(s.play_pos == s.write_pos && s.st_short_cbs == i + 1);
        for (unsigned j = 0; j < 3; ++j) {
            float expected = played * 147 / 160 == i ? ring[i % 4] : 0;
            assert(out[2 * j] == expected && out[2 * j + 1] == expected);
            if (expected) ++played;
        }
    }
    assert(played == 160);
}

static void check_rate_drain(int exhaust)
{
    struct ios_stream s = {0};
    float ring[] = {0.25f, 0.5f, 0.75f, 1.0f}, out[4] = {0};
    mono_stream(&s, ring, 4, 24000);
    s.write_pos = exhaust ? 1 : 4;
    ios_mix_stream(&s, out, 1, 2, 48000);
    assert(out[0] == ring[0] && !s.play_pos);

    /* Drain one source frame during suspension, independently of wall time. */
    s.drain_mach = ns_to_mach(1000000000ull);
    drain_now = s.drain_mach + ns_to_mach(50000);
    g_dev_suspended = 1;
    ios_stream_drain(&s);
    g_dev_suspended = 0;
    drain_now = 0;
    assert(s.play_pos == 1);

    /* Only a fully drained ring loses its half-frame offset. */
    s.write_pos = 4;
    memset(out, 0, sizeof(out));
    ios_mix_stream(&s, out, 2, 2, 48000);
    assert(out[0] == ring[1] && out[2] == ring[exhaust ? 1 : 2]);
    assert(s.play_pos == 2);
}

static void check_rate_boundaries(void)
{
    struct ios_stream s = {0};
    float ring[] = {0.25f, 0.5f, 0.75f, 1.0f}, out[6] = {0};
    mono_stream(&s, ring, 4, 24000);
    assert(!stream_register(&s));
    stream_handle handle = (stream_handle)(uintptr_t)&s;
    struct stream_handle_params reset = {.stream = handle};
    struct set_sample_rate_params change = {.stream = handle, .rate = 48000};

    /* An empty pass must not consume time. Retain the first sample for
     * its second use, even across a pause or a zero-length pass. */
    ios_mix_stream(&s, out, 1, 2, 48000);
    assert(!out[0] && !s.play_pos && s.st_short_cbs == 1);
    s.write_pos = 1;
    ios_mix_stream(&s, out, 1, 2, 48000);
    assert(out[0] == ring[0] && !s.play_pos && s.st_short_cbs == 1);
    AudioBufferList data = {1, {{2, 2 * sizeof(float), out + 2}}};
    atomic_store(&g_mix[0], &s);
    madeira_audio_set_paused(1);
    assert(!ios_audio_render_cb(NULL, NULL, NULL, 0, 1, &data));
    madeira_audio_set_paused(0);
    atomic_store(&g_mix[0], NULL);
    s.started = 0;
    ios_mix_stream(&s, out + 2, 1, 2, 48000);
    s.started = 1;
    ios_mix_stream(&s, out + 2, 0, 2, 48000);
    assert(!out[2] && !s.play_pos);
    ios_mix_stream(&s, out + 2, 1, 2, 48000);
    assert(out[2] == ring[0] && s.play_pos == 1);
    s.write_pos = 2;
    memset(out, 0, sizeof(out));
    ios_mix_stream(&s, out, 3, 2, 48000);
    assert(out[0] == ring[1] && out[2] == ring[1] && !out[4]);
    assert(s.play_pos == 2 && s.st_short_cbs == 2 && s.st_short == 2);

    /* A rate change preserves the source position, including a half frame
     * through the equal-rate path and a change of device denominator. */
    s.write_pos = 4;
    memset(out, 0, sizeof(out));
    ios_mix_stream(&s, out, 1, 2, 48000);
    assert(out[0] == ring[2] && s.play_pos == 2);
    assert(!ios_set_sample_rate(&change) && !change.result);
    ios_mix_stream(&s, out + 2, 1, 2, 48000);
    assert(out[2] == ring[2] && s.play_pos == 3);
    change.rate = 24000;
    assert(!ios_set_sample_rate(&change) && !change.result);
    memset(out, 0, sizeof(out));
    ios_mix_stream(&s, out, 2, 2, 96000);
    assert(out[0] == ring[3] && out[2] == ring[3] && s.play_pos == 4);

    /* A downsampling step cannot consume unwritten frames or charge a
     * missed skip against the next refill. */
    change.rate = 120000;
    assert(!ios_set_sample_rate(&change) && !change.result);
    s.write_pos = 5;
    ios_mix_stream(&s, out + 4, 1, 2, 48000);
    assert(out[4] == ring[0] && s.play_pos == 5 && s.st_short == 3);
    change.rate = 24000;
    assert(!ios_set_sample_rate(&change) && !change.result);
    s.write_pos = 6;
    memset(out, 0, sizeof(out));
    ios_mix_stream(&s, out, 1, 2, 48000);
    assert(out[0] == ring[1] && s.play_pos == 5);

    /* Reset discards both the queued frames and the fractional position. */
    s.started = 0;
    assert(!ios_reset(&reset) && !reset.result && !s.play_pos && !s.write_pos);
    s.write_pos = 1;
    s.started = 1;
    memset(out, 0, sizeof(out));
    ios_mix_stream(&s, out, 1, 2, 48000);
    assert(out[0] == ring[0] && !s.play_pos);
    ios_mix_stream(&s, out + 2, 1, 2, 48000);
    assert(out[2] == ring[0] && s.play_pos == 1);
    stream_unregister(&s);
}

int main(void)
{
    /* Two 48 kHz float clients with rear and side 5.1 masks, as observed
     * in Phantom Blade Zero. The first client stays silent. */
    struct ios_stream streams[2] = {0};
    float rings[2][Frames * DeckChannels] = {0};
    float scratch[Frames * DeckChannels];
    assert(!pthread_mutex_init(&g_streams_lock, NULL));
    check_slices(44100, 48000, 48000, 128);
    check_slices(48000, 44100, 44100, 128);
    check_slices(24000, 48000, 512, 1);
    check_slices(48000, 48000, 48000, 128);
    check_rate_boundaries();
    check_rate_refills();
    g_dev.running = 1;
    g_dev.channels = 2;
    g_dev.rate = 48000;
    deck_endpoint_ready = 1;
    check_rate_drain(0);
    check_rate_drain(1);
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
