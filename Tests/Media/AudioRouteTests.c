/* SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 GeekerwanLab
 * Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
 *
 * Standalone endpoint tests. All output and mixer operations are local stubs.
 */
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include "DeckSurround.h"

typedef uint32_t UINT32;
typedef int EDataFlow, HRESULT, OSStatus;
enum { eRender, E_FAIL = -1, S_OK = 0, noErr = 0, IOS_AUDIO_CHANNELS = 2, IOS_MAX_STREAMS = 3 };
struct ios_stream {
    UINT32 sample_rate;
    _Atomic int started;
};
static struct {
    int *au;
    _Atomic int running;
    int failed;
    UINT32 rate, channels;
} g_dev;
static pthread_mutex_t g_dev_lock = PTHREAD_MUTEX_INITIALIZER;
static _Atomic(struct ios_stream *) g_mix[IOS_MAX_STREAMS];
static int g_bg_halt, g_bg_keepalive, deck_mixer;
static _Atomic int g_dev_suspended, deck_render_error;
static _Atomic uint64_t deck_spatial_frames, deck_fallback_frames;
static _Atomic(DeckAudioStatus) deck_output;
static int unit, opens, starts, fail_open, fail_starts;

DeckAudioStatus ideck_audio_status(void) { return atomic_load(&deck_output); }

static int ios_dev_open_locked(const struct ios_stream *s, UINT32 channels)
{
    assert(!g_dev.au && !g_dev.failed);
    ++opens;
    g_dev.rate = s->sample_rate;
    g_dev.channels = channels;
    if (fail_open) {
        g_dev.failed = 1;
        return -1;
    }
    g_dev.au = &unit;
    return 0;
}

static OSStatus AudioOutputUnitStart(int *au)
{
    assert(pthread_mutex_trylock(&g_dev_lock) == EBUSY);
    assert(au == &unit && !g_dev.failed && !g_bg_halt && !g_dev_suspended);
    ++starts;
    if (!fail_starts) return noErr;
    --fail_starts;
    return -10;
}

static void AudioOutputUnitStop(int *au) { assert(au == &unit); }
static void AudioUnitUninitialize(int *au) { assert(au == &unit); }
static void AudioComponentInstanceDispose(int *au) { assert(au == &unit); }
static void deck_spatial_close(int *mixer) { *mixer = 0; }
static OSStatus deck_spatial_open(int *mixer, enum DeckRoute route, UINT32 rate)
{
    assert((route == DeckHeadphones || route == DeckSpeakers) && rate == 48000);
    *mixer = 1;
    return noErr;
}

#include "DeckAudioEndpoint.h"

static void check_route(enum DeckRoute route, int reset, int expected_opens, int expected_starts)
{
    opens = starts = 0;
    ideck_audio_route(route, reset);
    assert(opens == expected_opens && starts == expected_starts);
    assert(deck_endpoint_ready == (g_dev.au != NULL));
}

int main(void)
{
    (void)deck_log_output;
    (void)deck_speaker_property;
    struct ios_stream client = {.sample_rate = 48000, .started = 1};
    g_mix[IOS_MAX_STREAMS - 1] = &client;
    check_route(DeckStereo, 0, 0, 0); /* No unit to retry. */
    pthread_mutex_lock(&g_dev_lock);
    assert(!ios_dev_create_locked(&client));
    g_dev.running = 1;
    pthread_mutex_unlock(&g_dev_lock);

    /* The first headphone start fails after a successful open. */
    fail_starts = 1;
    check_route(DeckHeadphones, 0, 1, 1);
    assert(!g_dev.running && !g_dev.failed && deck_endpoint_ready && deck_mixer);
    check_route(DeckHeadphones, 0, 0, 1);
    assert(g_dev.running && deck_surround_enabled && deck_mixer);
    deck_spatial_frames = 64;
    check_route(DeckHeadphones, 0, 0, 0);
    assert(g_dev.running && deck_spatial_frames == 64);

    /* Reset rebuilds. Repeated failures get only one start per refresh. */
    fail_starts = 2;
    check_route(DeckHeadphones, 1, 1, 1);
    assert(!g_dev.running && !deck_spatial_frames);
    check_route(DeckHeadphones, 0, 0, 1);
    assert(!g_dev.running && !g_dev.failed && deck_endpoint_ready);
    g_bg_halt = 1;
    check_route(DeckHeadphones, 0, 0, 0);
    g_bg_halt = 0;
    g_dev_suspended = 1;
    check_route(DeckHeadphones, 0, 0, 0);
    g_dev_suspended = 0;
    client.started = 0;
    check_route(DeckHeadphones, 0, 0, 0);
    g_mix[IOS_MAX_STREAMS - 1] = NULL;
    check_route(DeckHeadphones, 0, 0, 0);
    assert(!g_dev.running && deck_endpoint_ready);
    g_bg_keepalive = 1;
    check_route(DeckHeadphones, 0, 0, 1);
    assert(g_dev.running);

    /* A failed open still needs a rebuild on the next route notification. */
    fail_open = 1;
    check_route(DeckSpeakers, 0, 1, 0);
    assert(g_dev.failed && !deck_endpoint_ready && !g_dev.running);
    fail_open = 0;
    pthread_mutex_lock(&g_dev_lock);
    assert(ios_dev_create_locked(&client) != 0);
    pthread_mutex_unlock(&g_dev_lock);
    check_route(DeckSpeakers, 0, 1, 1);
    assert(!g_dev.failed && g_dev.running && deck_endpoint_ready);

    /* A 5.1 start failure falls back once. Retry the resulting stereo unit. */
    fail_starts = 2;
    check_route(DeckDiscrete, 0, 2, 2);
    assert(!g_dev.running && g_dev.channels == 2 && !deck_surround_enabled);
    check_route(DeckDiscrete, 0, 0, 1);
    assert(g_dev.running && g_dev.channels == 2 && !deck_surround_enabled);
    check_route(DeckDiscrete, 0, 0, 0);

    /* Reset while suspended prepares 5.1. A later refresh can still fall back. */
    g_dev_suspended = 1;
    check_route(DeckDiscrete, 1, 1, 0);
    assert(!g_dev.running && g_dev.channels == DeckChannels && deck_surround_enabled);
    check_route(DeckDiscrete, 0, 0, 0);
    g_dev_suspended = 0;
    fail_starts = 1;
    check_route(DeckDiscrete, 0, 1, 2);
    assert(g_dev.running && g_dev.channels == 2 && !deck_surround_enabled);
    puts("Audio route retry, guards, reset and stereo fallback passed");
    return 0;
}
