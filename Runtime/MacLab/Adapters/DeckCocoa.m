// BG3's macOS executable calls NSApplicationMain. The application class,
// delegate and menu wiring belong to the guest's own bundle.
#import "AppKit.h"
#import "Controls.h"
#import "Drawing.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#import "DeckInput.h"
#include "DeckCursors.inc"

NSString *const NSApplicationDidBecomeActiveNotification = @"NSApplicationDidBecomeActiveNotification";
NSString *const NSImageNameStatusAvailable = @"NSStatusAvailable";
NSString *const NSImageNameStatusUnavailable = @"NSStatusUnavailable";
NSString *const NSPasteboardTypeString = @"public.utf8-plain-text";
NSString *const NSStringPboardType = @"NSStringPboardType";

// macOS exposes these scripting comparisons on NSObject. Limit their
// scope to URLs, used to distinguish the installation from a disk image.
@implementation NSURL (DeckURLComparison)
- (BOOL)isEqualTo:(id)other { return [self isEqual:other]; }
- (BOOL)isNotEqualTo:(id)other { return ![self isEqual:other]; }
@end

// The host has no separate desktop title bar and does not save windows
// across launches. Keep presentation hints local to the guest window.
static char titlebarTransparent;
@implementation NSWindow (DeckWindowAppearance)
- (void)setTitlebarAppearsTransparent:(BOOL)transparent {
    objc_setAssociatedObject(self, &titlebarTransparent, @(transparent), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
- (BOOL)titlebarAppearsTransparent { return [objc_getAssociatedObject(self, &titlebarTransparent) boolValue]; }
- (BOOL)isRestorable { return NO; }
- (void)setRestorable:(BOOL)value { (void)value; }
- (void)invalidateRestorableState {}
- (void)disableSnapshotRestoration {}
// The guest has a single desktop and no separate zoomed window state.
- (BOOL)isOnActiveSpace { return YES; }
- (BOOL)isZoomed { return NO; }
@end

@implementation NSColor (DeckColor)
+ (instancetype)darkGrayColor { return [self colorWithCalibratedWhite:1.0 / 3 alpha:1]; }
+ (instancetype)textColor { return [self blackColor]; }
+ (instancetype)colorWithRed:(CGFloat)red green:(CGFloat)green blue:(CGFloat)blue alpha:(CGFloat)alpha {
    return [self colorWithSRGBRed:red green:green blue:blue alpha:alpha];
}
@end

#include "DeckICNS.inc"

@implementation NSImage (DeckImages)
+ (instancetype)imageNamed:(NSString *)name {
    const char *path = AKGuestBundlePath();
    if (!path || !name.length || ![name isEqual:name.lastPathComponent]) return nil;
    NSString *directory = [@(path) stringByAppendingPathComponent:@"Contents/Resources"];
    NSString *stem = name.stringByDeletingPathExtension;
    NSString *extension = name.pathExtension.lowercaseString;
    if ([extension isEqual:@"icns"]) {
        CGSize points;
        CGImageRef pixels = DeckCreateIcon(DeckIconData(path, name), &points);
        if (pixels) {
            id icon = [[self alloc] initWithCGImage:pixels size:points];
            CGImageRelease(pixels);
            return icon;
        }
    }
    if (!extension.length) extension = @"png";
    if (![@[@"png", @"jpg", @"jpeg", @"gif"] containsObject:extension]) return nil;
    for (NSString *suffix in @[@"@3x", @"@2x", @""]) {
        NSString *file = [[stem stringByAppendingString:suffix] stringByAppendingPathExtension:extension];
        NSString *full = [directory stringByAppendingPathComponent:file];
        if (![NSFileManager.defaultManager fileExistsAtPath:full] ||
            ![full.stringByResolvingSymlinksInPath isEqual:full]) continue;
        UIImage *image = [UIImage imageWithContentsOfFile:full];
        if (image.CGImage) return [[self alloc] initWithCGImage:image.CGImage size:image.size];
    }
    return nil;
}
@end

#include "DeckBitmap.inc"

// AppKit coalesces layout requests until the next pass through the run loop.
static char layoutPending;
@implementation NSView (DeckLayout)
- (void)layout {}
- (instancetype)animator { return self; }
- (BOOL)needsLayout { return [objc_getAssociatedObject(self, &layoutPending) boolValue]; }
- (void)setNeedsLayout:(BOOL)needed {
    if (needed == self.needsLayout) return;
    objc_setAssociatedObject(self, &layoutPending, @(needed), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (needed) dispatch_async(dispatch_get_main_queue(), ^{
        if (self.needsLayout) {
            [self setNeedsLayout:NO];
            [self layout];
        }
    });
}
@end

#if !IDECK_RELEASE
static void describeWindow(NSView *view, unsigned depth) {
    if (!view || depth > 12) return;
    AKLog(@"AppKit view depth=%u %@ %@ flipped=%d hidden=%d opacity=%.2f", depth,
          NSStringFromClass(view.class), NSStringFromCGRect(view.frame), view.flipped, view.hidden, view.alphaValue);
    if ([view isKindOfClass:NSTextField.class]) {
        NSTextField *field = (NSTextField *)view;
        AKLog(@"Label chars=%lu native=%@", (unsigned long)field.stringValue.length,
              NSStringFromCGRect(field.ak_nativeIfLoaded.frame));
    }
    if (!view.hidden) for (NSView *child in view.subviews) describeWindow(child, depth + 1);
}

static uint64_t lastWindowRequest;
static __weak NSWindow *lastWindow;
static __weak NSView *lastContent;
static CGSize lastSize;
static CGFloat lastScale;

// Native launcher controls are not Metal drawables. Only sample the host
// view of the foreground guest on an explicit, numbered diagnostic request.
__attribute__((visibility("default"))) BOOL DeckLabWindow(uint64_t request) {
    if (!request || !NSThread.isMainThread ||
        ![NSProcessInfo.processInfo.arguments containsObject:@"--deck-diagnostic"]) return NO;
    UIView *host = NSApp.keyWindow.ak_hostView;
    UIWindow *window = host.window;
    if (!window.isKeyWindow || window.hidden || host.hidden ||
        window.windowScene.activationState != UISceneActivationStateForegroundActive ||
        window.rootViewController.presentedViewController || CGRectIsEmpty(host.bounds)) return NO;
    describeWindow(NSApp.keyWindow.contentView, 0);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    // The virtual desktop is already in pixels. Keep window diagnostics at
    // 1:1 too, without a second Retina multiplier on memory-limited devices.
    format.scale = 1;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:host.bounds format:format];
    __block BOOL captured = NO;
    NSData *png = [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *context) {
        captured = [host drawViewHierarchyInRect:host.bounds afterScreenUpdates:YES];
    }];
    if (!captured || !png.length) return NO;
    NSString *name = [NSString stringWithFormat:@"Documents/native-window-%llu.png", (unsigned long long)request];
    if (![png writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:name]
                   options:NSDataWritingWithoutOverwriting error:NULL]) return NO;
    lastWindowRequest = request;
    lastWindow = NSApp.keyWindow;
    lastContent = lastWindow.contentView;
    lastSize = host.bounds.size;
    lastScale = format.scale;
    return YES;
}

@protocol DeckPointerTarget
- (void)touchPointAt:(CGPoint)point;
- (void)touchButton:(unsigned)button pressed:(BOOL)pressed;
@end

// One click on the same guest surface as the most recent window image.
// Do not dispatch to UIKit alerts, the keyboard, a web page or a new window.
__attribute__((visibility("default"))) BOOL DeckLabClick(NSString *action) {
    if (!NSThread.isMainThread || !lastWindowRequest ||
        ![NSProcessInfo.processInfo.arguments containsObject:@"--deck-diagnostic"]) return NO;
    NSArray<NSString *> *fields = [action componentsSeparatedByString:@":"];
    if (fields.count != 4 || ![fields.firstObject isEqual:@"click"] ||
        ![fields[1] isEqual:@(lastWindowRequest).stringValue]) return NO;
    lastWindowRequest = 0;
    NSWindow *window = NSApp.keyWindow;
    UIView<DeckPointerTarget> *host = (id)window.ak_hostView;
    if (!window || window != lastWindow || !lastContent || window.contentView != lastContent ||
        !host.window.isKeyWindow || host.hidden || host.window.hidden || AKMouseIsCaptured() ||
        host.window.rootViewController.presentedViewController ||
        host.window.windowScene.activationState != UISceneActivationStateForegroundActive ||
        !CGSizeEqualToSize(lastSize, host.bounds.size) || lastScale <= 0 ||
        ![host respondsToSelector:@selector(touchPointAt:)] ||
        ![host respondsToSelector:@selector(touchButton:pressed:)]) return NO;
    for (int i = 2; i <= 3; i++) {
        NSString *axis = fields[i];
        if (!axis.length || axis.length > 5 || strspn(axis.UTF8String, "0123456789") != axis.length) return NO;
    }
    CGPoint point = CGPointMake(fields[2].integerValue / lastScale, fields[3].integerValue / lastScale);
    if (!CGRectContainsPoint(host.bounds, point) || [host hitTest:point withEvent:nil] != host) return NO;
    [host touchPointAt:point];
    [host touchButton:0 pressed:YES];
    [host touchButton:0 pressed:NO];
    return YES;
}

#endif
@interface NSBundle (DeckNibLoading)
- (BOOL)loadNibNamed:(NSString *)name owner:(id)owner topLevelObjects:(NSArray *__autoreleasing *)out;
@end

// The runner uses a keyed desktop archive. Build its game window and
// connect only the known object outlets, without decoding arbitrary classes.
extern BOOL DeckUsesRunnerGL(void);
static BOOL runnerMenu(NSApplication *app) {
    Class cls = NSClassFromString(@"Mac_RunnerAppDelegate");
    Class glClass = NSClassFromString(@"YYGLView");
    if (![cls isSubclassOfClass:NSObject.class] || ![glClass isSubclassOfClass:NSView.class] ||
        ![cls instancesRespondToSelector:@selector(applicationDidFinishLaunching:)]) return NO;
    for (NSString *key in @[@"window", @"view", @"glView"]) {
        Ivar ivar = class_getInstanceVariable(cls, key.UTF8String);
        if (!ivar || ivar_getTypeEncoding(ivar)[0] != '@') return NO;
    }
    id delegate = [cls new];
    NSRect frame = CGRectMake(0, 0, 966, 620);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:15 backing:2 defer:NO];
    NSView *content = window.contentView;
    NSView *gl = [[glClass alloc] initWithFrame:frame];
    if (!delegate || !window || !content || !gl) return NO;
    gl.autoresizingMask = 2 | 16;
    [content addSubview:gl];
    [delegate setValue:window forKey:@"window"];
    [delegate setValue:content forKey:@"view"];
    [delegate setValue:gl forKey:@"glView"];
    objc_setAssociatedObject(app, &runnerMenu, @[delegate, window], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    window.delegate = delegate;
    app.delegate = delegate;
    [window makeFirstResponder:gl];
    [window makeKeyAndOrderFront:nil];
    return app.delegate == delegate;
}

// Some versions of the Unity desktop player ship a keyed MainMenu
// archive. The Swift verifier recognized the menu using the Steam bytes.
// Supply only its three fixed outlets, never a general-purpose unarchiver.
static BOOL playerMenu(NSApplication *app) {
    Class cls = NSClassFromString(@"PlayerAppDelegate");
    if (![cls isSubclassOfClass:NSObject.class] ||
        ![cls instancesRespondToSelector:@selector(applicationDidFinishLaunching:)]) return NO;
    NSArray<NSString *> *keys = @[@"m_FullscreenMenuItem", @"m_HideMenuItem", @"m_QuitMenuItem"];
    NSArray *titles = @[@"Fullscreen", @"Hide", @"Quit"];
    for (NSString *key in keys) {
        Ivar ivar = class_getInstanceVariable(cls, key.UTF8String);
        if (!ivar || ivar_getTypeEncoding(ivar)[0] != '@') return NO;
    }
    id delegate = [cls new];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:titles[i] action:NULL keyEquivalent:@""];
        [delegate setValue:item forKey:keys[i]];
        [menu addItem:item];
    }
    app.mainMenu = menu;
    objc_setAssociatedObject(app, &playerMenu, delegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    app.delegate = delegate;
    SEL awake = @selector(awakeFromNib);
    if ([delegate respondsToSelector:awake]) ((void (*)(id, SEL))objc_msgSend)(delegate, awake);
    return app.delegate == delegate;
}

// The caller may recover and try again. Report only a numeric outcome,
// never the nib name, game class or path.
static BOOL DeckApplicationMenuReady(Class<DeckSessionBridge> bridge, NSApplication *app, BOOL loaded) {
    BOOL connected = loaded && app.delegate != nil;
    if ([bridge respondsToSelector:@selector(runtimeIssue:code:)])
        [bridge runtimeIssue:12 code:(connected ? 0 : 1)];
    return connected;
}

int DeckApplicationMain(void) {
    const char *path = AKGuestBundlePath();
    if (!path || !NSThread.isMainThread) return EXIT_FAILURE;
    NSBundle *bundle = [NSBundle bundleWithPath:@(path)];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
        [bundle.bundlePath stringByAppendingPathComponent:@"Contents/Info.plist"]];
    NSString *name = info[@"NSPrincipalClass"];
    NSString *nib = info[@"NSMainNibFile"];
    Class principal = name.length ? NSClassFromString(name) : Nil;
    if (![principal isSubclassOfClass:NSApplication.class] || !nib.length || ![nib.lastPathComponent isEqual:nib]) {
        AKLog(@"Invalid application class or main nib: %@, %@", name, nib);
        return EXIT_FAILURE;
    }
    NSApplication *app = (NSApplication *)[principal sharedApplication];
    if (![app isKindOfClass:principal]) return EXIT_FAILURE;
    Class<DeckSessionBridge> bridge = (Class)NSClassFromString(@"DeckMacSession");
    BOOL player = [name isEqual:@"PlayerApplication"] && [nib isEqual:@"MainMenu"] &&
                  [bridge respondsToSelector:@selector(usesPlayerMenu)] && [bridge usesPlayerMenu];
    BOOL runner = DeckUsesRunnerGL() && [name isEqual:@"YYApplication"] && [nib isEqual:@"MainMenu"];
    BOOL loaded = runner ? runnerMenu(app) : player ? playerMenu(app) :
        [bundle loadNibNamed:nib owner:app topLevelObjects:NULL];
    if (!DeckApplicationMenuReady(bridge, app, loaded)) {
        AKLog(@"Main nib did not connect the application delegate for %@", name);
        return EXIT_FAILURE;
    }
    AKLog(@"Application ready: %@ delegate=%@", name, NSStringFromClass([app.delegate class]));
    [app run];
    return EXIT_SUCCESS;
}

// Keep the retired delegate and window retained so guest -dealloc never
// executes against reset __DATA during an in-process self-re-exec.
static NSMutableArray *deckRetiredCocoaObjects;
__attribute__((visibility("default")))
void DeckRetireCocoaMenusForReexec(NSApplication *app) {
    if (!app) return;
    if (!deckRetiredCocoaObjects) deckRetiredCocoaObjects = [NSMutableArray new];
    for (NSValue *key in @[[NSValue valueWithPointer:&runnerMenu], [NSValue valueWithPointer:&playerMenu]]) {
        const void *ptr = key.pointerValue;
        id obj = objc_getAssociatedObject(app, ptr);
        if (obj) {
            [deckRetiredCocoaObjects addObject:obj];
            objc_setAssociatedObject(app, ptr, nil, OBJC_ASSOCIATION_ASSIGN);
        }
    }
    id delegate = app.delegate;
    if (delegate) {
        [deckRetiredCocoaObjects addObject:delegate];
        [NSNotificationCenter.defaultCenter removeObserver:delegate];
        app.delegate = nil;
    }
}

// macOS Launch Services cannot register applications or change URL handlers
// from an iOS sandbox. Report unimpErr to the optional desktop integration.
OSStatus LSRegisterURL(CFURLRef url, Boolean update) { return -4; }
OSStatus LSSetDefaultHandlerForURLScheme(CFStringRef scheme, CFStringRef bundle) { return -4; }

@interface DeckModal : NSObject
@property(strong) NSWindow *window;
@property(strong) DeckModal *previous;
@property NSInteger response;
@property BOOL stopped;
@end
@implementation DeckModal
@end

static DeckModal *modal;

@interface DeckWaitingGame : NSObject <DeckWaitingApplication>
@end
@implementation DeckWaitingGame
+ (BOOL)canAskToQuit {
    extern BOOL DeckApplicationLoopReady(void);
    if (!NSThread.isMainThread || !NSApp.running || !DeckApplicationLoopReady() ||
        modal || NSApp.keyWindow || NSApp.mainWindow) return NO;
    return [NSApp.delegate respondsToSelector:@selector(applicationShouldTerminate:)];
}
+ (void)askToQuit {
    if ([self canAskToQuit]) [NSApp terminate:nil];
}
@end

@implementation NSApplication (DeckModalWindows)
- (NSWindow *)modalWindow { return modal.window; }
- (NSInteger)runModalForWindow:(NSWindow *)window {
    if (!NSThread.isMainThread || !window) return -1001;
    DeckModal *session = [DeckModal new];
    session.window = window;
    session.previous = modal;
    session.response = -1001;
    modal = session;
    @try {
        if (!window.visible || !window.keyWindow) [window makeKeyAndOrderFront:nil];
        AKLog(@"Modal window ready: %@", NSStringFromClass(window.class));
#if !IDECK_RELEASE
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--deck-diagnostic"])
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if (NSApp.keyWindow == window && window.visible) describeWindow(window.contentView, 0);
            });
#endif
        while (!session.stopped && window.visible) {
            @autoreleasepool {
                NSEvent *event = [self nextEventMatchingMask:NSUIntegerMax
                                                  untilDate:[NSDate dateWithTimeIntervalSinceNow:0.04]
                                                     inMode:NSDefaultRunLoopMode dequeue:YES];
                if (event && (!event.window || event.window == window)) [self sendEvent:event];
            }
        }
    } @finally {
        modal = session.previous;
        AKLog(@"Modal window returned %ld", (long)session.response);
    }
    return session.response;
}
- (void)stopModalWithCode:(NSInteger)response {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self stopModalWithCode:response]; });
        return;
    }
    if (!modal || modal.stopped) return;
    modal.response = response;
    modal.stopped = YES;
    CFRunLoopWakeUp(CFRunLoopGetMain());
}
- (void)stopModal { [self stopModalWithCode:-1000]; }
- (void)abortModal { [self stopModalWithCode:-1001]; }
@end

@interface NSWorkspaceOpenConfiguration : NSObject
@property(copy) NSArray *arguments;
@property(copy) NSDictionary *environment;
@property BOOL activates, createsNewApplicationInstance;
@end
@implementation NSWorkspaceOpenConfiguration
+ (instancetype)configuration { return [self new]; }
@end

@interface NSWorkspace : NSObject
@end
@implementation NSWorkspace
+ (instancetype)sharedWorkspace {
    static NSWorkspace *workspace;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        workspace = [self new];
        for (NSString *name in @[UIAccessibilityDarkerSystemColorsStatusDidChangeNotification,
                                 UIAccessibilityReduceMotionStatusDidChangeNotification,
                                 UIAccessibilityReduceTransparencyStatusDidChangeNotification,
                                 UIAccessibilityVoiceOverStatusDidChangeNotification]) {
            [NSNotificationCenter.defaultCenter addObserver:workspace selector:@selector(deckAccessibilityChanged:)
                                                     name:name object:nil];
        }
    });
    return workspace;
}
- (NSNotificationCenter *)notificationCenter { return NSNotificationCenter.defaultCenter; }
- (void)deckAccessibilityChanged:(NSNotification *)note {
    extern NSString *const NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification;
    [NSNotificationCenter.defaultCenter postNotificationName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification
                                                      object:self];
}
- (BOOL)accessibilityDisplayShouldIncreaseContrast { return UIAccessibilityDarkerSystemColorsEnabled(); }
- (BOOL)accessibilityDisplayShouldReduceMotion { return UIAccessibilityIsReduceMotionEnabled(); }
- (BOOL)accessibilityDisplayShouldReduceTransparency { return UIAccessibilityIsReduceTransparencyEnabled(); }
- (BOOL)isVoiceOverEnabled { return UIAccessibilityIsVoiceOverRunning(); }
- (BOOL)openURL:(NSURL *)url { return NO; }
- (BOOL)openFile:(NSString *)path { return NO; }
// Keep host applications invisible to both legacy and modern lookups.
- (NSString *)fullPathForApplication:(NSString *)name { return nil; }
- (NSURL *)URLForApplicationToOpenURL:(NSURL *)url { return nil; }
- (NSURL *)URLForApplicationWithBundleIdentifier:(NSString *)name { return nil; }
- (void)openApplicationAtURL:(NSURL *)url configuration:(NSWorkspaceOpenConfiguration *)config
           completionHandler:(void (^)(id, NSError *))handler {
#if !defined(NSWorkspace)
    const char *bundlePath = AKGuestBundlePath();
    if (bundlePath && url.fileURL) {
        NSString *target = url.path.stringByResolvingSymlinksInPath;
        NSString *own = @(bundlePath).stringByResolvingSymlinksInPath;
        if (target.length && own.length && [target isEqualToString:own]) {
            BOOL (*schedule)(NSArray *, NSDictionary *) =
                (BOOL (*)(NSArray *, NSDictionary *))dlsym(RTLD_DEFAULT, "AKScheduleBundleReexec");
            if (schedule && schedule(config.arguments, config.environment)) {
                if (handler) dispatch_async(dispatch_get_main_queue(), ^{ handler(NSApp, nil); });
                return;
            }
        }
    }
#endif
    if (handler) dispatch_async(dispatch_get_main_queue(), ^{
        handler(nil, [NSError errorWithDomain:NSOSStatusErrorDomain code:-4 userInfo:nil]);
    });
}
@end

// Guest clipboard only. There is no implicit read of the phone's pasteboard.
@interface NSPasteboard : NSObject
@property(copy) NSString *text;
@property NSInteger changeCount;
@end
@implementation NSPasteboard
+ (instancetype)generalPasteboard {
    static NSPasteboard *board;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ board = [self new]; });
    return board;
}
- (NSInteger)clearContents { @synchronized(self) { self.text = nil; return ++_changeCount; } }
- (NSInteger)declareTypes:(NSArray *)types owner:(id)owner { return [self clearContents]; }
- (BOOL)setString:(NSString *)text forType:(NSString *)type {
    if (![type isEqual:NSPasteboardTypeString] && ![type isEqual:NSStringPboardType]) return NO;
    @synchronized(self) { self.text = text; ++_changeCount; }
    return YES;
}
- (NSString *)stringForType:(NSString *)type {
    return ([type isEqual:NSPasteboardTypeString] || [type isEqual:NSStringPboardType]) ? self.text : nil;
}
@end

@interface NSNib : NSObject
@property(copy) NSString *name;
@property(strong) NSBundle *bundle;
@end
@implementation NSNib
- (instancetype)initWithNibNamed:(NSString *)name bundle:(NSBundle *)bundle {
    if ((self = [super init])) {
        if (!name.length || ![name isEqual:name.lastPathComponent]) return nil;
        _name = name.copy;
        const char *path = AKGuestBundlePath();
        _bundle = bundle ?: (path ? [NSBundle bundleWithPath:@(path)] : nil);
        if (!_bundle) return nil;
    }
    return self;
}
- (BOOL)instantiateWithOwner:(id)owner topLevelObjects:(NSArray *__autoreleasing *)objects {
    return [_bundle loadNibNamed:_name owner:owner topLevelObjects:objects];
}
- (BOOL)instantiateNibWithOwner:(id)owner topLevelObjects:(NSArray *__autoreleasing *)objects {
    return [self instantiateWithOwner:owner topLevelObjects:objects];
}
@end

// Keep images in their AppKit layer order. A separate UIImageView above
// every custom layer would cover the launcher's own buttons.
@interface NSImageView : NSControl
@property(nonatomic, strong) NSImage *image;
@property(nonatomic) NSUInteger imageScaling;
@end
@implementation NSImageView
// NSView already positions the image layer. Do not mount AKNativeView's
// separate UIKit view above it, where it would intercept touches.
- (void)ak_place {}
- (id)objectValue { return self.image; }
- (void)setObjectValue:(id)value {
    if (value && ![value isKindOfClass:NSImage.class])
        [NSException raise:NSInvalidArgumentException format:@"NSImageView expects an NSImage"];
    self.image = value;
}
- (void)updateImage {
    self.wantsLayer = YES;
    CGImageRef pixels = [_image CGImageForProposedRect:NULL context:nil hints:nil];
    CGFloat width = _image.size.width;
    self.layer.contentsScale = pixels && width > 0 ? CGImageGetWidth(pixels) / width : 1;
    self.layer.contentsGravity = _imageScaling == 1 ? kCAGravityResize :
                                 _imageScaling == 2 ? kCAGravityCenter : kCAGravityResizeAspect;
    self.layer.contents = (__bridge id)pixels;
}
- (void)setImageScaling:(NSUInteger)scaling {
    _imageScaling = scaling;
    [self updateImage];
}
- (void)setImage:(NSImage *)image {
    _image = image;
    [self updateImage];
}
@end

@interface NSAnimationContext : NSObject
@property(nonatomic) NSTimeInterval duration;
@property BOOL allowsImplicitAnimation;
@property(copy) void (^completionHandler)(void);
@end
@implementation NSAnimationContext
+ (NSMutableArray *)stack {
    NSMutableDictionary *dict = NSThread.currentThread.threadDictionary;
    if (!dict[@"DeckAnimationStack"]) dict[@"DeckAnimationStack"] = [NSMutableArray new];
    return dict[@"DeckAnimationStack"];
}
+ (NSAnimationContext *)currentContext { return self.stack.lastObject; }
+ (void)beginGrouping {
    NSAnimationContext *context = [self new];
    context.duration = self.currentContext ? self.currentContext.duration : .25;
    [self.stack addObject:context];
    [CATransaction begin];
    [CATransaction setAnimationDuration:context.duration];
}
+ (void)endGrouping {
    NSAnimationContext *context = self.currentContext;
    if (!context) return;
    [self.stack removeLastObject];
    if (context.completionHandler) [CATransaction setCompletionBlock:context.completionHandler];
    [CATransaction commit];
}
+ (void)runAnimationGroup:(void (^)(NSAnimationContext *))changes completionHandler:(void (^)(void))done {
    [self beginGrouping];
    @try { self.currentContext.completionHandler = done; if (changes) changes(self.currentContext); }
    @finally { [self endGrouping]; }
}
+ (void)runAnimationGroup:(void (^)(NSAnimationContext *))changes {
    [self runAnimationGroup:changes completionHandler:nil];
}
- (void)setDuration:(NSTimeInterval)value {
    _duration = value;
    if ([NSAnimationContext currentContext] == self) [CATransaction setAnimationDuration:value];
}
@end

// Keep the stock adapter's real UIKit presentation. Preserve the legacy
// return code for each button, even if no alternate button was supplied.
@interface NSAlert : NSObject
@property(copy) NSString *messageText, *informativeText;
@property NSUInteger alertStyle;
- (id)addButtonWithTitle:(NSString *)title;
- (NSInteger)runModal;
@end
static NSInteger legacyAlert(NSUInteger style, NSString *title, NSString *message,
                             NSString *first, NSString *second, NSString *third, va_list arguments) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = title ?: @"";
    alert.informativeText = [[NSString alloc] initWithFormat:message ?: @"" arguments:arguments];
    alert.alertStyle = style;
    [alert addButtonWithTitle:first ?: @"OK"];
    if (second) [alert addButtonWithTitle:second];
    if (third) [alert addButtonWithTitle:third];
    NSInteger result = [alert runModal];
    if (result == 1000) return 1;
    if (result == 1001 && second) return 0;
    if (third && result == (second ? 1002 : 1001)) return -1;
    return -2;
}
NSInteger NSRunCriticalAlertPanel(NSString *title, NSString *message, NSString *a, NSString *b, NSString *c, ...) {
    va_list args;
    va_start(args, c);
    NSInteger value = legacyAlert(2, title, message, a, b, c, args);
    va_end(args);
    return value;
}
NSInteger NSRunInformationalAlertPanel(NSString *title, NSString *message, NSString *a, NSString *b, NSString *c, ...) {
    va_list args;
    va_start(args, c);
    NSInteger value = legacyAlert(1, title, message, a, b, c, args);
    va_end(args);
    return value;
}
