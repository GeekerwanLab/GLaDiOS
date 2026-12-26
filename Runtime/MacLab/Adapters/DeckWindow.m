// AppKit names used by the original Mac event loop. The adapter already posts
// these notifications. Export the matching constants for pointer imports too.
#import "AppKit.h"
#import <UIKit/UIKit.h>

NSString *const NSApplicationDidChangeScreenParametersNotification =
    @"NSApplicationDidChangeScreenParametersNotification";
NSString *const NSApplicationDidResignActiveNotification = @"NSApplicationDidResignActiveNotification";
NSString *const NSEventTrackingRunLoopMode = @"NSEventTrackingRunLoopMode";
NSString *const NSWindowDidBecomeKeyNotification = @"NSWindowDidBecomeKeyNotification";
NSString *const NSWindowDidResignKeyNotification = @"NSWindowDidResignKeyNotification";
NSString *const NSWindowDidMoveNotification = @"NSWindowDidMoveNotification";
NSString *const NSWindowDidResizeNotification = @"NSWindowDidResizeNotification";
NSString *const NSWindowWillCloseNotification = @"NSWindowWillCloseNotification";

#if !IDECK_RELEASE
@protocol DeckKeyTarget
- (void)touchScrollBy:(CGPoint)delta;
- (void)touchKey:(unsigned short)code characters:(NSString *)characters pressed:(BOOL)pressed;
@end

// A physical test has no attached Mac keyboard. Send one ordinary key press
// to the foreground guest through the same path as the on-screen keyboard.
// No system input, network listener, repeating key or automatic confirmation.
__attribute__((visibility("default"))) BOOL DeckLabPress(NSString *key) {
    if (!NSThread.isMainThread ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive)
        return NO;
    id target = NSApp.keyWindow.ak_hostView;
    if (![target respondsToSelector:@selector(touchKey:characters:pressed:)]) {
        fprintf(stderr, "[deck] key refused: no active guest view\n");
        return NO;
    }
    if ([key isEqualToString:@"scroll-down"] || [key isEqualToString:@"scroll-up"]) {
        if (![target respondsToSelector:@selector(touchScrollBy:)]) return NO;
        CGFloat y = [key isEqualToString:@"scroll-down"] ? -3.0 : 3.0;
        [target touchScrollBy:CGPointMake(0, y)];
        fprintf(stderr, "[deck] guest scroll %g\n", y);
        return YES;
    }
    unsigned short code;
    NSString *characters;
    if ([key isEqualToString:@"space"]) {
        code = 49;
        characters = @" ";
    } else if ([key isEqualToString:@"return"]) {
        code = 36;
        characters = @"\r";
    } else if ([key isEqualToString:@"up"]) {
        code = 126;
        characters = @"\uf700";
    } else if ([key isEqualToString:@"down"]) {
        code = 125;
        characters = @"\uf701";
    } else if ([key isEqualToString:@"escape"]) {
        code = 53;
        characters = @"\033";
    } else
        return NO;
    [target touchKey:code characters:characters pressed:YES];
    fprintf(stderr, "[deck] guest key down %u\n", code);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [target touchKey:code characters:characters pressed:NO];
        fprintf(stderr, "[deck] guest key up %u\n", code);
    });
    return YES;
}
#endif
