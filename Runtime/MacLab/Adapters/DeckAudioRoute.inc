// SPDX-License-Identifier: GPL-3.0-only
// Older FMOD versions use the legacy device API. Forward the stream
// layout to our AudioObject implementation so its count, channels and
// byte size refer to the exact same active AVAudioSession output.
static OSStatus DeckRouteStreams(AudioDeviceID device, Boolean input, UInt32 *size,
                                 Boolean *writable, void *data, bool info) {
    if (!size) return '!siz';
    AKPropertyAddress address = {'slay', input ? 'inpt' : 'outp', 0};
    if (writable) *writable = false;
    if (info) return AudioObjectGetPropertyDataSize(device, &address, 0, NULL, size);
    return AudioObjectGetPropertyData(device, &address, 0, NULL, size, data);
}
