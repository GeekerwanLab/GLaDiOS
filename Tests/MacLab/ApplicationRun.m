// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#include <assert.h>

// Use the adapter's launch, notification, run and stop methods. Substitute a
// single controlled run-loop turn, so a lost stop: fails instead of hanging.
@interface NSApplication : NSObject {
    BOOL _launched, _inRun;
}
@property(weak) id delegate;
@property(readonly, getter=isRunning) BOOL running;
@property(readonly) BOOL dispatching;
@property(readonly) int turns, drains;
- (void)run;
- (void)stop:(id)sender;
- (void)finishLaunching;
@end
@implementation NSApplication
- (BOOL)dispatching { return _inRun; }
- (instancetype)currentRunLoop { return self; }
- (BOOL)runMode:(NSString *)mode beforeDate:(NSDate *)date {
    assert(_running && _inRun && !_turns && [mode isEqual:NSDefaultRunLoopMode] && date);
    ++_turns;
    [self stop:nil];
    return YES;
}
- (void)ak_drain { ++_drains; }
#define NSRunLoop self
#define AKLog(...) ((void)0)
#include "ApplicationRun.inc"
#undef NSRunLoop
#undef AKLog
@end

typedef NS_ENUM(int, Case) { Normal, DelegateStop, ObserverStop, Manual, Thrown };
@interface LaunchDelegate : NSObject
@property Case test;
@property int will, did;
@end
@implementation LaunchDelegate
- (void)applicationWillFinishLaunching:(NSNotification *)note {
    NSApplication *app = note.object;
    assert(!app.dispatching && app.running == (self.test != Manual));
    ++_will;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSApplication *app = note.object;
    assert(!app.dispatching && app.running == (self.test != Manual));
    assert(_will == 1 && !_did);
    ++_did;
    if (self.test == DelegateStop) [app stop:nil];
    if (self.test == Thrown) [NSException raise:@"LaunchError" format:@"test"];
}
@end

static void check(Case test) {
    NSApplication *app = [NSApplication new];
    LaunchDelegate *delegate = [LaunchDelegate new];
    delegate.test = test;
    app.delegate = delegate;
    __block int notifications = 0;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    id token = [center addObserverForName:@"NSApplicationDidFinishLaunchingNotification" object:app
        queue:nil usingBlock:^(NSNotification *note) {
            assert(note.object == app && !app.dispatching && delegate.did == 1);
            assert(app.running == (test != DelegateStop && test != Manual));
            ++notifications;
            if (test == ObserverStop) [app stop:nil];
        }];
    assert(!app.running);
    if (test == Manual) [app finishLaunching];
    @try {
        [app run];
        assert(test != Thrown);
    } @catch (NSException *exception) {
        assert(test == Thrown && [exception.name isEqual:@"LaunchError"]);
    }
    assert(!app.running && !app.dispatching);
    assert(delegate.will == 1 && delegate.did == 1 && notifications == (test != Thrown));
    assert(app.turns == (test == Normal || test == Manual) && app.drains == app.turns);
    if (test == DelegateStop || test == ObserverStop) {
        [app run];
        assert(!app.running && !app.dispatching && app.turns == 1 && app.drains == 1);
        assert(delegate.will == 1 && delegate.did == 1 && notifications == 1);
    }
    [center removeObserver:token];
}

int main(void) {
    @autoreleasepool {
        for (Case test = Normal; test <= Thrown; ++test) check(test);
        puts("PASS: application running state, launch events, stop and deferred input");
    }
}
