/* SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 GeekerwanLab
 * Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
 *
 * Exercise the restored driver's render and timer paths with a synthetic
 * clock. No output unit is opened or started. Build from the repo root.
 * xcrun clang -I"$native/build/ntdll-unix" Tests/Media/AudioResumeTests.c -framework AudioToolbox -o "$out/AudioResumeTests" */
#include <assert.h>
#include <AudioToolbox/AudioToolbox.h>
#include <mach/mach_time.h>

static uint64_t now_ns = 1000000000;
static OSStatus fake_io(AudioUnit unit) { assert(unit); return noErr; }
#define mach_absolute_time() now_ns
#define kAudioUnitSubType_RemoteIO kAudioUnitSubType_DefaultOutput
#define AudioOutputUnitStart fake_io
#define AudioOutputUnitStop fake_io
#include "DriverProbe.c"
#undef AudioOutputUnitStop
#undef AudioOutputUnitStart
#undef mach_absolute_time

int main(void)
{
    enum { Frames = 128, Millisecond = 1000000 };
    float ring[Frames], out[4];
    for (unsigned i = 0; i < Frames; ++i) ring[i] = (i + 1) / 256.0f;
    struct ios_stream s = {
        .sample_rate = 24000, .channels = 1, .frame_bytes = sizeof(float), .sample_bits = 32,
        .is_float = 1, .mixable = 1, .started = 1, .ring = (BYTE *)ring,
        .buffer_frames = Frames, .write_pos = Frames, .drain_mach = now_ns
    };
    g_timebase.numer = g_timebase.denom = 1;
    g_dev.au = (AudioUnit)(void *)&g_dev;
    g_dev.running = deck_endpoint_ready = 1;
    g_dev.rate = 48000;
    g_dev.channels = 2;
    ios_build_mix_gains(&s, 4);
    g_mix[0] = &s;
    AudioBufferList data = {1, {{2, sizeof(out), out}}};

    assert(!unsetenv("MADEIRA_AUDIO_RESUME"));
    assert(madeira_audio_session_event(0) == -1 && !g_dev_suspended && g_dev.running);
    assert(!setenv("MADEIRA_AUDIO_RESUME", "1", 1));

    /* The player pauses halfway through a 24 kHz frame. The timer ticks
     * long enough to empty the ring, then iOS resumes before the player. */
    assert(!ios_audio_render_cb(NULL, NULL, NULL, 0, 1, &data) && out[0] == ring[0]);
    uint64_t before = s.play_pos;
    madeira_audio_set_paused(1);
    assert(madeira_audio_session_event(0) == 0 && g_dev_suspended);
    now_ns += 10 * Millisecond;
    ios_stream_drain(&s);
    assert(s.play_pos == before && s.write_pos == Frames);
    assert(madeira_audio_session_event(1) == 2 && !g_dev_suspended);
    assert(!ios_audio_render_cb(NULL, NULL, NULL, 0, 2, &data));
    assert(!out[0] && !out[1] && !out[2] && !out[3] && s.play_pos == before);
    madeira_audio_set_paused(0);
    assert(!ios_audio_render_cb(NULL, NULL, NULL, 0, 2, &data));
    assert(out[0] == ring[before] && out[2] == ring[1]);

    /* Now iOS stops first. Normal drain advances 24 frames per ms. */
    before = s.play_pos;
    assert(madeira_audio_session_event(0) == 0 && g_dev_suspended);
    now_ns += Millisecond;
    ios_stream_drain(&s);
    assert(s.play_pos == before + 24);

    /* No timer tick in the pause. A duplicate resume halfway through the
     * next millisecond must preserve all 24 frames of active time. */
    madeira_audio_set_paused(1);
    now_ns += 10 * Millisecond;
    madeira_audio_set_paused(0);
    now_ns += Millisecond / 2;
    madeira_audio_set_paused(0);
    now_ns += Millisecond / 2;
    ios_stream_drain(&s);
    assert(s.play_pos == before + 48);
    now_ns += 10 * Millisecond;
    ios_stream_drain(&s);
    assert(s.play_pos == Frames && s.write_pos == Frames);
    puts("Paused audio, interrupted playback and repeated resume passed");
}
