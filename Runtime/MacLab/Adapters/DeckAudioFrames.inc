// SPDX-License-Identifier: GPL-3.0-only
// Desktop output units take a frame count. The iOS audio route takes a
// preferred duration and can choose another one. Read back its actual size.
#include <math.h>
static OSStatus DeckRequestFrames(const void *data, UInt32 size) {
    UInt32 frames;
    if (!data || size != sizeof frames) return kAudioUnitErr_InvalidPropertyValue;
    memcpy(&frames, data, sizeof frames);
    AVAudioSession *session = AVAudioSession.sharedInstance;
    double rate = session.sampleRate;
    if (!frames || !isfinite(rate) || rate <= 0 || frames > rate) return kAudioUnitErr_InvalidPropertyValue;
    return [session setPreferredIOBufferDuration:frames / rate error:NULL]
        ? noErr : kAudioUnitErr_CannotDoInCurrentContext;
}
static OSStatus DeckReadFrames(void *data, UInt32 *size) {
    if (!data || !size || *size < sizeof(UInt32)) return kAudioUnitErr_InvalidPropertyValue;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    double count = session.IOBufferDuration * session.sampleRate;
    if (!isfinite(count) || count < 1 || count > UINT32_MAX) return kAudioUnitErr_CannotDoInCurrentContext;
    UInt32 frames = (UInt32)llround(count);
    memcpy(data, &frames, sizeof frames);
    *size = sizeof frames;
    return noErr;
}
