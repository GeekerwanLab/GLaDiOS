// SPDX-License-Identifier: GPL-3.0-only
// Test conversion only. Never create an audio device or play anything.
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <assert.h>
@interface TestSession : NSObject
@property double sampleRate, IOBufferDuration, requested;
@property BOOL canChange;
@end
@implementation TestSession
+ (instancetype)sharedInstance {
    static TestSession *session;
    if (!session) session = [TestSession new];
    return session;
}
- (BOOL)setPreferredIOBufferDuration:(double)value error:(NSError **)error {
    (void)error;
    self.requested = value;
    return self.canChange;
}
@end
#define AVAudioSession TestSession
#include "Adapters/DeckAudioFrames.inc"

int main(void) {
    @autoreleasepool {
        TestSession *session = TestSession.sharedInstance;
        UInt32 frames = 512, size = sizeof frames;
        assert(DeckRequestFrames(&frames, size) != noErr);
        session.sampleRate = 48000;
        assert(DeckRequestFrames(&frames, size) != noErr);
        session.canChange = YES;
        assert(DeckRequestFrames(&frames, size - 1) != noErr);
        assert(DeckRequestFrames(NULL, size) != noErr);
        assert(DeckRequestFrames(&frames, size) == noErr);
        assert(fabs(session.requested - 512.0 / 48000) < 1e-9);
        session.IOBufferDuration = 0.005;
        assert(DeckReadFrames(&frames, &size) == noErr && frames == 240);
        assert(DeckReadFrames(&frames, NULL) != noErr);
        session.sampleRate = NAN;
        assert(DeckReadFrames(&frames, &size) != noErr);
        assert(DeckRequestFrames(&frames, size) != noErr);
        puts("PASS: audio frame preference, actual duration, bad formats and unavailable routes");
    }
    return 0;
}
