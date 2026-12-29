// SPDX-License-Identifier: GPL-3.0-only
// Exercise fixed outlets, delegate lifetime and the system-interface
// diagnostics without UIKit or any game files.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <assert.h>

@interface NSMenuItem : NSObject
@property(copy) NSString *title;
@end
@implementation NSMenuItem
- (instancetype)initWithTitle:(NSString *)title action:(SEL)action keyEquivalent:(NSString *)key {
    assert(!action && !key.length);
    if ((self = [super init])) self.title = title;
    return self;
}
@end
@interface NSMenu : NSObject
@property(strong) NSMutableArray *items;
@end
@implementation NSMenu
- (instancetype)initWithTitle:(NSString *)title {
    assert(!title.length);
    if ((self = [super init])) self.items = [NSMutableArray new];
    return self;
}
- (void)addItem:(NSMenuItem *)item { [self.items addObject:item]; }
@end
@interface NSApplication : NSObject
@property(weak) id delegate;
@property(strong) NSMenu *mainMenu;
@end
@implementation NSApplication
@end

@interface PlayerAppDelegate : NSObject {
    NSMenuItem *m_FullscreenMenuItem;
    NSMenuItem *m_HideMenuItem;
    NSMenuItem *m_QuitMenuItem;
}
@property BOOL awake;
@end
@implementation PlayerAppDelegate
- (void)applicationDidFinishLaunching:(id)note { (void)note; }
- (void)awakeFromNib {
    assert([m_FullscreenMenuItem.title isEqual:@"Fullscreen"]);
    assert([m_HideMenuItem.title isEqual:@"Hide"]);
    assert([m_QuitMenuItem.title isEqual:@"Quit"]);
    assert(!self.awake);
    self.awake = YES;
}
@end
@protocol DeckSessionBridge <NSObject>
+ (void)runtimeIssue:(int32_t)kind code:(int32_t)code;
@end
static int menuReports, lastResult;
@interface MenuBridge : NSObject <DeckSessionBridge>
@end
@implementation MenuBridge
+ (void)runtimeIssue:(int32_t)kind code:(int32_t)code {
    assert(kind == 12);
    lastResult = code;
    ++menuReports;
}
@end
#include "PlayerMenu.inc"
#include "LaunchIssue.inc"

static unsigned observed;
static void DeckMacRuntimeIssue(int32_t kind, int32_t code) {
    assert(kind == 7 && code == 1);
    assert(!strcmp(DeckMacImportIssue(), "-[AGXTestDevice isLowPower]"));
    observed++;
    errno = EIO;
}
#include "ObservedException.inc"

static void check(NSString *reason, NSString *expected) {
    missingImport[0] = 0;
    failedSelector([NSException exceptionWithName:NSInvalidArgumentException reason:reason userInfo:nil]);
    const char *issue = DeckMacImportIssue();
    if (expected) assert(issue && [@(issue) isEqual:expected]);
    else assert(!issue);
}

int main(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication new];
        assert(!DeckApplicationMenuReady(MenuBridge.class, app, NO));
        assert(menuReports == 1 && lastResult == 1);
        assert(!DeckApplicationMenuReady(MenuBridge.class, app, YES));
        assert(menuReports == 2 && lastResult == 1);
        @autoreleasepool { assert(playerMenu(app)); }
        assert(!DeckApplicationMenuReady(MenuBridge.class, app, NO));
        assert(menuReports == 3 && lastResult == 1);
        assert(DeckApplicationMenuReady(MenuBridge.class, app, YES));
        assert(menuReports == 4 && lastResult == 0);
        assert(DeckApplicationMenuReady(Nil, app, YES));
        assert(!DeckApplicationMenuReady(Nil, app, NO));
        assert(DeckApplicationMenuReady((Class)NSObject.class, app, YES));
        assert(menuReports == 4);
        assert(app.mainMenu.items.count == 3);
        assert([(PlayerAppDelegate *)app.delegate awake]);
        NSString *suffix = @"]: unrecognized selector sent to instance 0x1234";
        check([@"-[NSWorkspace accessibilityDisplayShouldIncreaseContrast" stringByAppendingString:suffix],
              @"-[NSWorkspace accessibilityDisplayShouldIncreaseContrast]");
        check([@"+[NSColor colorUsingColorSpace:" stringByAppendingString:suffix], @"+[NSColor colorUsingColorSpace:]");
        check([@"-[Guest privateData:" stringByAppendingString:suffix], nil);
        check([@"-[NSWorkspace /tmp/private" stringByAppendingString:suffix], nil);
        check(@"Unsupported input", nil);
        check(@"-[NSWindow value]", nil);
        check([@"-[NSWindow test name" stringByAppendingString:suffix], nil);
        check([@"-[NSWindow test" stringByPaddingToLength:130 withString:@"A" startingAtIndex:0], nil);
        check(nil, nil);
        DeckMacMissingImport("OBJC_CLASS_$_NSWindow");
        assert(!strcmp(DeckMacImportIssue(), "NSWindow"));
        missingImport[0] = 0;
        DeckMacMissingImport("/private/tmp/not-an-import");
        assert(DeckMacImportIssue() == NULL);
        NSException *issue = [NSException exceptionWithName:NSInvalidArgumentException
            reason:[@"-[AGXTestDevice isLowPower" stringByAppendingString:suffix] userInfo:nil];
        DeckMacObserveException(issue);
        assert(observed == 0);
        observingStartup = true;
        DeckMacMissingImport("NSMenu");
        errno = EPERM;
        DeckMacObserveException(issue);
        assert(errno == EPERM && observed == 1 && !strcmp(DeckMacImportIssue(), "NSMenu"));
        puts("PASS: player menu wiring, delegate lifetime and filtered startup diagnostics");
    }
    return 0;
}
