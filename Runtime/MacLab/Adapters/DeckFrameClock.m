// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import "DeckInput.h"
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <os/lock.h>
#include <math.h>

// One short buffer per attachment, drained twice a second by the HUD.
// Never touch the drawable's pixels, texture usage or command buffer.
@interface DeckMacFrameClock : NSObject <DeckMacFrameSource>
- (void)record:(double)timestamp;
@end

#if !TARGET_OS_SIMULATOR
// UI activation and teardown are serialized on the main thread. A late
// Metal callback can retain its old clock, never the replacement.
static char clockKey;
static __weak DeckMacFrameClock *current;
static id<CAMetalDrawable> (*nextDrawable)(id, SEL);

static id<CAMetalDrawable> timedDrawable(CAMetalLayer *layer, SEL selector) {
    DeckMacFrameClock *clock = objc_getAssociatedObject(layer, &clockKey);
    id<CAMetalDrawable> drawable = nextDrawable(layer, selector);
    if (clock && drawable) {
        [drawable addPresentedHandler:^(id<MTLDrawable> frame) {
            [clock record:frame.presentedTime];
        }];
    }
    return drawable;
}
#endif

@implementation DeckMacFrameClock {
    __weak CALayer *_layer;
    os_unfair_lock _lock;
    double _times[256];
    NSUInteger _size;
}

+ (instancetype)sourceForLayer:(CALayer *)layer {
    DeckMacFrameClock *clock = [self new];
    clock->_layer = layer;
#if !TARGET_OS_SIMULATOR
    if (![layer isKindOfClass:CAMetalLayer.class]) return clock;
    [current stop];
    Method method = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    if (!method) return clock;
    // Keep the original target immutable so a render already in flight
    // still sees the same implementation during teardown or reactivation.
    static dispatch_once_t once;
    dispatch_once(&once, ^{ nextDrawable = (void *)method_getImplementation(method); });
    if (!nextDrawable || method_getImplementation(method) != (IMP)nextDrawable) return clock;
    current = clock;
    objc_setAssociatedObject(layer, &clockKey, clock, OBJC_ASSOCIATION_RETAIN);
    method_setImplementation(method, (IMP)timedDrawable);
#endif
    return clock;
}

- (void)stop {
#if !TARGET_OS_SIMULATOR
    if (current != self) return;
    current = nil;
    Method method = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    if (method && method_getImplementation(method) == (IMP)timedDrawable) {
        method_setImplementation(method, (IMP)nextDrawable);
    }
    CALayer *layer = _layer;
    if (layer && objc_getAssociatedObject(layer, &clockKey) == self) {
        objc_setAssociatedObject(layer, &clockKey, nil, OBJC_ASSOCIATION_RETAIN);
    }
#endif
    _layer = nil;
}

- (void)record:(double)time {
    if (!isfinite(time) || time <= 0) return;
    os_unfair_lock_lock(&_lock);
    if (_size < 256) _times[_size++] = time;
    os_unfair_lock_unlock(&_lock);
}

- (void)drainTimes:(void (NS_NOESCAPE ^)(double *times, NSInteger count))consume {
    double times[256];
    os_unfair_lock_lock(&_lock);
    NSUInteger count = _size;
    memcpy(times, _times, count * sizeof(double));
    _size = 0;
    os_unfair_lock_unlock(&_lock);
    // Sorting and any later recording must be able to proceed independently.
    if (count) consume(times, (NSInteger)count);
}

- (NSArray<NSNumber *> *)drain {
    __block NSMutableArray<NSNumber *> *result = nil;
    [self drainTimes:^(double *times, NSInteger count) {
        result = [NSMutableArray arrayWithCapacity:count];
        for (NSInteger i = 0; i < count; ++i) [result addObject:@(times[i])];
    }];
    return result ?: @[];
}
@end
