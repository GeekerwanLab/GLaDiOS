// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <UIKit/UIKit.h>
#import "DeckInput.h"
#include <assert.h>

// Simulator SDKs do not vend presentation timestamps. Feed synthetic
// callbacks directly to the same bounded buffer used by the device.
@interface DeckMacFrameClock : NSObject <DeckMacFrameSource>
- (void)record:(double)timestamp;
@end

int main(void) {
    @autoreleasepool {
        CALayer *layer = [CALayer layer];
        DeckMacFrameClock *clock = [DeckMacFrameClock sourceForLayer:layer];
        [clock record:0];
        [clock record:-1];
        [clock record:NAN];
        [clock record:INFINITY];
        assert(clock.drain.count == 0);
        __block NSInteger batches = 0;
        [clock drainTimes:^(double *times, NSInteger count) { ++batches; }];
        assert(batches == 0);
        for (NSInteger frame = 0; frame < 60; ++frame) [clock record:1 + (double)frame / 60.0];
        NSArray<NSNumber *> *readings = clock.drain;
        assert(readings.count == 60 && readings.firstObject.doubleValue == 1);
        assert(fabs(readings.lastObject.doubleValue - (1 + 59.0 / 60.0)) < 1e-9);
        assert(clock.drain.count == 0);
        dispatch_apply(1024, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t n) {
            [clock record:1 + (double)n];
        });
        [clock drainTimes:^(double *times, NSInteger count) {
            ++batches;
            assert(count == 256);
            for (NSInteger i = 0; i < count; ++i) assert(times[i] >= 1 && times[i] <= 1024);
            // Re-enter recording during the callback. It must neither deadlock
            // nor alias the batch the consumer is allowed to reorder.
            [clock record:1100];
            times[0] = -1;
        }];
        assert(batches == 1);
        assert([clock.drain isEqualToArray:@[@1100]]);
        for (NSInteger i = 0; i < 300; ++i) [clock record:i + 1];
        assert(clock.drain.count == 256);
        [clock stop];
        DeckMacFrameClock *next = [DeckMacFrameClock sourceForLayer:layer];
        [clock record:10];
        assert(next.drain.count == 0);
        [next record:20];
        assert(next.drain.firstObject.doubleValue == 20);
        [next stop];
        puts("PASS Mac HUD timestamps, bounded concurrent buffer and late callback isolation");
    }
    return 0;
}
