/* SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 GeekerwanLab
 * Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
 *
 * Run separately with MADEIRA_AUDIO_DIAG=0 and =1. The driver caches the flag. */
#include <assert.h>
#include <stdio.h>
#include <time.h>
#include <AudioToolbox/AudioToolbox.h>
#define kAudioUnitSubType_RemoteIO kAudioUnitSubType_DefaultOutput
static FILE *probe_log;
#define time(t) ((time_t)100) /* Keep both streams within one reporting interval. */
#define fprintf(stream, ...) fprintf(probe_log, __VA_ARGS__)
#include "DriverProbe.c"
#undef fprintf
#undef time

/* Use a fresh mixer slot for each first packet. ml1065 reports its mask
 * immediately and clears it for the next ten-second window. */
static void check_signal(unsigned slot, float pulse, int diag, const char *stats)
{
    float input[DeckChannels] = {INFINITY, -INFINITY, NAN, 0, pulse};
    float ring[DeckChannels] = {0}, output[2] = {0};
    struct ios_stream s = {
        .channels = DeckChannels, .sample_rate = 48000, .sample_bits = 32,
        .frame_bytes = sizeof(input), .is_float = 1, .mixable = 1, .started = 1,
        .buffer_frames = 1, .scratch_frames = 1, .pending_frames = 1,
        .ring = (BYTE *)ring, .render_scratch = (BYTE *)input, .create_mach = mach_absolute_time()
    };
    char *log = NULL;
    size_t length = 0;
    probe_log = open_memstream(&log, &length);
    assert(probe_log);
    ios_build_mix_gains(&s, DeckMask51);
    assert(!stream_register(&s));
    atomic_store(&g_mix[slot], &s);
    struct release_render_buffer_params put = {.stream = (stream_handle)(uintptr_t)&s, .written_frames = 1};
    ios_release_render_buffer(&put);
    assert(!put.result && s.write_pos == 1 && !memcmp(ring, input, sizeof(input)));
    ios_mix_stream(&s, output, 1, 2, 48000);
    assert(s.play_pos == 1 && output[0] == pulse * IOS_GAIN_M3DB && output[1] == 0);
    atomic_store(&g_mix[slot], NULL);
    stream_unregister(&s);
    assert(!fclose(probe_log));

    int active = fabsf(pulse) >= 0.001f;
    assert(s.audible_logged == (diag && active));
    if (diag) {
        assert(strstr(log, "ml1065") && strstr(log, stats));
        assert(strstr(log, active ? "active_inputs=0x10\n" : "active_inputs=0x0\n"));
    } else {
        assert(!strstr(log, "ml1065"));
        assert(s.active_inputs == (active ? 1u << DeckLS : 0));
    }
    free(log);
}

/* Leave a clipped sample in an unfinished window, then reuse the same slot
 * for a silent stereo stream. Its first packet must report only two samples. */
static void check_slot_reuse(void)
{
    char *log = NULL;
    size_t length = 0;
    probe_log = open_memstream(&log, &length);
    assert(probe_log);
    for (int pass = 0; pass < 2; ++pass) {
        unsigned channels = pass ? 2 : DeckChannels;
        float input[DeckChannels] = {0}, ring[2 * DeckChannels] = {0};
        struct ios_stream s = {
            .channels = channels, .sample_rate = 48000, .sample_bits = 32,
            .frame_bytes = channels * sizeof(float), .is_float = 1, .mixable = 1,
            .buffer_frames = 2, .scratch_frames = 1, .pending_frames = 1,
            .ring = (BYTE *)ring, .render_scratch = (BYTE *)input, .create_mach = mach_absolute_time()
        };
        assert(!stream_register(&s));
        atomic_store(&g_mix[4], &s);
        struct release_render_buffer_params put = {.stream = (stream_handle)(uintptr_t)&s, .written_frames = 1};
        ios_release_render_buffer(&put);
        assert(!put.result);
        if (!pass) {
            input[0] = 1.0f;
            s.pending_frames = 1;
            ios_release_render_buffer(&put);
            assert(!put.result && s.active_inputs == 1);
        }
        atomic_store(&g_mix[4], NULL);
        stream_unregister(&s);
    }
    assert(!fclose(probe_log));
    assert(strstr(log, "ml1065 slot=4 source: 2 samples, mean|x|=0.0000 peak=0.000 clipped=0 "));
    free(log);
}

int main(void)
{
    const char *mode = getenv("MADEIRA_AUDIO_DIAG");
    int diag = mode && !strcmp(mode, "1");
    assert(!setenv("MADEIRA_AUDIO_DOWNMIX", "1", 1));
    assert(!pthread_mutex_init(&g_streams_lock, NULL));
    deck_endpoint_ready = 1;
    check_signal(0, 0.0f, diag, " 6 samples, mean|x|=0.0000 peak=0.000 clipped=0 ");
    check_signal(1, 0.25f, diag, " 6 samples, mean|x|=0.0417 peak=0.250 clipped=0 ");
    check_signal(2, -0.001f, diag, " 6 samples, mean|x|=0.0002 peak=0.001 clipped=0 ");
    check_signal(3, -0.99f, diag, " 6 samples, mean|x|=0.1650 peak=0.990 clipped=1 ");
    if (diag) check_slot_reuse();
    assert(!pthread_mutex_destroy(&g_streams_lock));
    printf("Finite input statistics passed (MADEIRA_AUDIO_DIAG=%d)\n", diag);
}
