// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#include <assert.h>

// Compile the guest workspace without AppKit or UIKit.
#define NSWorkspace GuestWorkspace
#define NSWorkspaceOpenConfiguration GuestOpenConfiguration
#define UIAccessibilityDarkerSystemColorsStatusDidChangeNotification @"contrast"
#define UIAccessibilityReduceMotionStatusDidChangeNotification @"motion"
#define UIAccessibilityReduceTransparencyStatusDidChangeNotification @"transparency"
#define UIAccessibilityVoiceOverStatusDidChangeNotification @"voice"
#define UIAccessibilityDarkerSystemColorsEnabled() NO
#define UIAccessibilityIsReduceMotionEnabled() NO
#define UIAccessibilityIsReduceTransparencyEnabled() NO
#define UIAccessibilityIsVoiceOverRunning() NO
NSString *const NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification = @"display";
#include "Workspace.inc"

int main(void) {
    @autoreleasepool {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSWorkspace *workspace;
        __block unsigned completions = 0;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            @autoreleasepool {
                assert(!NSThread.isMainThread);
                workspace = [NSWorkspace sharedWorkspace];
                assert(workspace);
                assert(![workspace fullPathForApplication:@"Missing"]);
                assert(![workspace fullPathForApplication:@"Missing.app"]);
                assert(![workspace fullPathForApplication:@""]);
                assert(![workspace fullPathForApplication:nil]);
                NSURL *url = [NSURL fileURLWithPath:@"/Applications/Missing.app" isDirectory:YES];
                assert(![workspace URLForApplicationWithBundleIdentifier:@"invalid.example.missing"]);
                assert(![workspace URLForApplicationToOpenURL:url]);
                assert(![workspace openURL:url] && ![workspace openFile:url.path]);
                NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
                [workspace openApplicationAtURL:url configuration:config completionHandler:nil];
                [workspace openApplicationAtURL:url configuration:config completionHandler:^(id app, NSError *error) {
                    assert(NSThread.isMainThread && !app);
                    assert([error.domain isEqual:NSOSStatusErrorDomain] && error.code == -4);
                    ++completions;
                }];
            }
            dispatch_semaphore_signal(done);
        });
        assert(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)));
        assert(workspace == [NSWorkspace sharedWorkspace] && !completions);
        for (int i = 0; i < 100 && !completions; ++i) {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
        }
        assert(completions == 1);
        puts("PASS: worker workspace lookups and asynchronous refusal to open external apps");
    }
    return 0;
}
