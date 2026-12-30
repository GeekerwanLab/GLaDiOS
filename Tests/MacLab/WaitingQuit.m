// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import "Waiting.h"
#include <assert.h>
#import <objc/runtime.h>

// Exercise the prepared adapter's termination loop with a harmless process end.
static int mode, requests, notifications, endings;
static id modal;
static void AKEndProcess(int status) { assert(status == 0); ++endings; }
#define AKLog(...) ((void)0)

@interface WaitingApp : NSObject {
    BOOL _terminating, _terminationPending, _terminationApproved;
}
@property BOOL running, inRun;
@property(strong) id keyWindow, mainWindow, delegate;
- (void)terminate:(id)sender;
- (void)replyToApplicationShouldTerminate:(BOOL)answer;
@end
static WaitingApp *NSApp;

@implementation WaitingApp
@synthesize delegate = _delegate;
- (void)ak_notify:(NSString *)name sel:(SEL)selector {
    assert([name isEqual:@"NSApplicationWillTerminateNotification"]);
    assert(sel_isEqual(selector, NSSelectorFromString(@"applicationWillTerminate:")));
    ++notifications;
}
#include "RunLoopReady.inc"
#include "WaitingTermination.inc"
@end

@interface WaitingDelegate : NSObject
@end
@implementation WaitingDelegate
- (NSUInteger)applicationShouldTerminate:(id)sender {
    assert(sender == NSApp && NSThread.isMainThread);
    ++requests;
    if (mode < 2) return (NSUInteger)mode;
    // A response from a worker is also delivered via the main queue.
    dispatch_queue_t queue = (mode & 1) ? dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0) : dispatch_get_main_queue();
    dispatch_async(queue, ^{ [NSApp replyToApplicationShouldTerminate:mode < 4]; });
    return 2;
}
@end

#include "WaitingBridge.inc"

void WaitingBegin(int reply) {
    mode = reply;
    requests = notifications = endings = 0;
    NSApp = [WaitingApp new];
    NSApp.delegate = [WaitingDelegate new];
    NSApp.running = YES;
    NSApp.inRun = YES;
    modal = nil;
}
void WaitingInvalidate(int reason) {
    switch (reason) {
        case 1: NSApp.running = NO; break;
        case 2: NSApp.delegate = nil; break;
        case 3: NSApp.keyWindow = [NSObject new]; break;
        case 4: NSApp.mainWindow = [NSObject new]; break;
        case 5: modal = [NSObject new]; break;
        case 6: NSApp.inRun = NO; break;
        default: assert(0);
    }
}
int WaitingRequests(void) { return requests; }
int WaitingEnds(void) { assert(endings == notifications); return endings; }
