// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#include <assert.h>
#include "DeckComputerName.h"

typedef UInt32 AudioDeviceID;
typedef struct { UInt32 mSelector, mScope, mElement; } AKPropertyAddress;
static unsigned calls;
static OSStatus AudioObjectGetPropertyDataSize(AudioDeviceID device, const AKPropertyAddress *address,
                                              UInt32 n, const void *qualifier, UInt32 *size) {
    assert(device == 42 && address->mSelector == 'slay' && address->mScope == 'outp');
    assert(!n && !qualifier && !address->mElement && size);
    *size = 24;
    calls++;
    return 0;
}
static OSStatus AudioObjectGetPropertyData(AudioDeviceID device, const AKPropertyAddress *address,
                                          UInt32 n, const void *qualifier, UInt32 *size, void *data) {
    assert(device == 42 && address->mSelector == 'slay' && address->mScope == 'inpt');
    assert(!n && !qualifier && !address->mElement && size && data);
    calls++;
    return *size < 8 ? '!siz' : 0;
}
#include "Adapters/DeckAudioRoute.inc"

int main(void) {
    @autoreleasepool {
        CFStringEncoding encoding = 0;
        for (int i = 0; i < 32; ++i) {
            CFStringRef name = DeckCopyComputerName(NULL, i ? NULL : &encoding);
            assert(name && CFEqual(name, CFSTR("GLaDiOS")) && encoding == kCFStringEncodingUTF8);
            CFRelease(name);
        }
        UInt32 size = 0;
        Boolean writable = true;
        assert(DeckRouteStreams(42, false, NULL, NULL, NULL, true) == '!siz');
        assert(!DeckRouteStreams(42, false, &size, &writable, NULL, true));
        assert(size == 24 && !writable);
        char bytes[24];
        assert(!DeckRouteStreams(42, true, &size, NULL, bytes, false));
        size = 1;
        assert(DeckRouteStreams(42, true, &size, NULL, bytes, false) == '!siz' && calls == 3);
        puts("PASS: desktop name, retained result, legacy audio scope, sizing, read-only and errors");
    }
}
