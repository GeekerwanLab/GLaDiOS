// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CGError.h>
#import <CoreGraphics/CGImage.h>
#include <assert.h>

// Only this test's guest objects exist. Do not load AppKit or GameKit.
@interface NSResponder : NSObject @end
@implementation NSResponder @end
@interface NSWindow : NSResponder
@property(nonatomic) NSInteger windowNumber;
@property(nonatomic) CGRect frame;
@property(nonatomic) BOOL visible;
@end
@implementation NSWindow @end
@interface GuestApp : NSObject
@property(nonatomic, copy) NSArray<NSWindow *> *windows;
@end
@implementation GuestApp @end
static GuestApp *NSApp;
static NSString *const kCGWindowOwnerName = @"kCGWindowOwnerName";
static const char *bundle;
static const char *AKGuestBundlePath(void) { return bundle; }

// Keep the legacy function independent of the Mac SDK declaration.
#define TickCount GuestTickCount
#import "DeckDesktopImports.inc"

#import "DeckTextInput.inc"

@interface FixtureClient : NSObject <DeckMarkedTextClient> @end
@implementation FixtureClient
- (NSArray<NSString *> *)validAttributesForMarkedText { return @[@"NSGlyphInfo"]; }
@end

static void input(void) {
    assert(!NSTextInputContext.currentInputContext);
    assert(![[NSTextInputContext alloc] initWithClient:nil]);
    NSTextInputContext *context;
    @autoreleasepool {
        FixtureClient *client = [FixtureClient new];
        context = [[NSTextInputContext alloc] initWithClient:client];
        assert(context.client == client && context.acceptsGlyphInfo);
        [context activate];
        assert(NSTextInputContext.currentInputContext == context);
        assert(![context handleEvent:[NSObject new]]);
        [context discardMarkedText];
        [context invalidateCharacterCoordinates];
        NSMutableArray *locales = [NSMutableArray arrayWithObject:@"en"];
        context.allowedInputSourceLocales = locales;
        [locales removeAllObjects];
        assert([context.allowedInputSourceLocales isEqual:@[@"en"]]);
        context.selectedKeyboardInputSource = @"unsupported";
        assert(!context.selectedKeyboardInputSource && !context.keyboardInputSources.count);
        NSTextInputContext *next = [[NSTextInputContext alloc] initWithClient:client];
        [next activate];
        [context deactivate];
        assert(NSTextInputContext.currentInputContext == next);
        [next deactivate];
        assert(!NSTextInputContext.currentInputContext);
        [context activate];
        assert(context.client == client);
    }
    assert(!context.client && !NSTextInputContext.currentInputContext);
}

static void names(void) {
#define CHECK_NAME(symbol) assert([symbol isEqual:@#symbol])
    CHECK_NAME(NSApplicationWillTerminateNotification);
    CHECK_NAME(NSFilenamesPboardType);
    CHECK_NAME(NSWindowDidBecomeMainNotification);
    CHECK_NAME(NSWindowDidResignMainNotification);
    CHECK_NAME(NSWindowDidEndSheetNotification);
    CHECK_NAME(NSWindowWillBeginSheetNotification);
    CHECK_NAME(NSWorkspaceDidActivateApplicationNotification);
    CHECK_NAME(NSWorkspaceDidDeactivateApplicationNotification);
    CHECK_NAME(NSWorkspaceDidWakeNotification);
    CHECK_NAME(NSWorkspaceWillSleepNotification);
    CHECK_NAME(kCGWindowBounds);
    CHECK_NAME(kCGWindowNumber);
#undef CHECK_NAME
    __block unsigned count = 0;
    NSNotificationCenter *center = [NSNotificationCenter new];
    id token = [center addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil
                               usingBlock:^(NSNotification *note) { (void)note; ++count; }];
    [center postNotificationName:NSWindowDidBecomeMainNotification object:nil];
    [center postNotificationName:@"NSApplicationWillTerminateNotification" object:nil];
    [center removeObserver:token];
    assert(count == 1);
}

static NSArray *windows(uint32_t options, uint32_t window) {
    return CFBridgingRelease(CGWindowListCopyWindowInfo(options, window));
}

static void display(void) {
    void *configuration = &configuration;
    assert(CGBeginDisplayConfiguration(&configuration) == kCGErrorNotImplemented && !configuration);
    assert(CGBeginDisplayConfiguration(NULL) == kCGErrorNotImplemented);
    assert(CGConfigureDisplayWithDisplayMode(NULL, 1, NULL, NULL) == kCGErrorNotImplemented);
    assert(CGCompleteDisplayConfiguration(NULL, 0) == kCGErrorNotImplemented);
    assert(!CGWindowListCreateImage(CGRectMake(1, 2, 3, 4), 0, 1, 0));

    NSApp = [GuestApp new];
    NSWindow *front = [NSWindow new];
    front.visible = YES;
    front.windowNumber = 7;
    front.frame = CGRectMake(4, 9, 800, 600);
    NSApp.windows = @[[NSWindow new], front];
    assert(windows(0, 0).count == 0);
    bundle = "/Fixture.app";
    assert(windows(0, 0).count == 1 && !windows(8, 10).count);
    NSDictionary *row = windows(8, 7).firstObject;
    assert([row[kCGWindowOwnerName] isEqual:@"Fixture"] && [row[kCGWindowNumber] isEqual:@7]);
    CGRect bounds;
    assert(CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)row[kCGWindowBounds], &bounds));
    assert(CGRectEqualToRect(bounds, front.frame));
    front.visible = NO;
    assert(windows(0, 0).count == 0);
    NSApp = nil;
}

int main(void) {
    @autoreleasepool {
        names();
        input();
        display();
        uint64_t start = NSProcessInfo.processInfo.systemUptime * 60.0;
        uint32_t ticks = TickCount();
        uint64_t end = NSProcessInfo.processInfo.systemUptime * 60.0;
        assert((uint32_t)(ticks - (uint32_t)start) <= end - start);

        GKDialogController *dialog = [GKDialogController sharedDialogController];
        assert(dialog && dialog == [GKDialogController sharedDialogController]);
        @autoreleasepool {
            NSWindow *window = [NSWindow new];
            dialog.parentWindow = window;
            assert(dialog.parentWindow == window);
            assert(![dialog presentViewController:[NSObject new]]);
            [dialog dismiss:nil];
        }
        assert(!dialog.parentWindow);
        puts("PASS: desktop data imports, virtual window bounds, display refusal, ticks, text input and dialog lifetime");
    }
}
