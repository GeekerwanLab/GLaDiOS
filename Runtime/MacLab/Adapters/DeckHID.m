// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
//
// Virtual Xbox 360 IOKit HID gamepad adapter for macOS games running on iOS.
// Games using libYoYoGamepad (GameMaker), GLFW, legacy Unity InputManager,
// SFML, Allegro, older SDL2/Godot, etc. enumerate controllers via IOHIDManager
// rather than GameController.framework. This adapter exposes GLaDiOS's unified
// touch + external controller (DeckMacGamepad) as a standard USB Xbox 360 HID
// device (045e:028e, rev 0, GUID 030000005e0400008e02000000000000) and steps
// aside if the game claims the GameController profile instead.
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <string.h>

#if __has_include(<IOKit/hid/IOHIDLib.h>)
#import <IOKit/hid/IOHIDLib.h>
#else
// iPhoneOS SDK omits <IOKit/hid/*.h> even though IOKit.tbd exports all IOHID* symbols.
typedef struct __IOHIDManager *IOHIDManagerRef;
typedef struct __IOHIDDevice *IOHIDDeviceRef;
typedef struct __IOHIDElement *IOHIDElementRef;
typedef struct __IOHIDValue *IOHIDValueRef;
typedef uint32_t IOHIDElementCookie;
typedef uint32_t IOHIDElementType;
typedef uint32_t IOHIDValueScaleType;
typedef void (*IOHIDCallback)(void *context, IOReturn result, void *sender);
typedef void (*IOHIDDeviceCallback)(void *context, IOReturn result, void *sender, IOHIDDeviceRef device);
typedef void (*IOHIDValueCallback)(void *context, IOReturn result, void *sender, IOHIDValueRef value);

enum {
    kIOHIDElementTypeInput_Misc = 1,
    kIOHIDElementTypeInput_Button = 2,
    kIOHIDElementTypeInput_Axis = 3,
    kIOHIDValueScaleTypePhysical = 0,
    kIOHIDValueScaleTypeCalibrated = 1,
};

IOReturn IOHIDManagerClose(IOHIDManagerRef manager, IOOptionBits options);
#endif

#define DECK_IOKIT_PATH "/System/Library/Frameworks/IOKit.framework/IOKit"

static void *deckHIDRealFunction(const char *name, void *wrapper) {
    void *fn = dlsym(RTLD_NEXT, name);
    if (!fn || fn == wrapper) {
        void *handle = dlopen(DECK_IOKIT_PATH, RTLD_LAZY | RTLD_NOLOAD);
        fn = handle ? dlsym(handle, name) : NULL;
        if (handle) dlclose(handle);
    }
    if (fn == wrapper) fn = NULL;
    return fn;
}

#define DECK_HID_REAL(name)                                                       \
    static __typeof__(name) *real_##name = NULL;                                  \
    static dispatch_once_t once_##name;                                           \
    dispatch_once(&once_##name, ^{                                                \
        real_##name = (__typeof__(name) *)deckHIDRealFunction(#name, (void *)name); \
    })

@protocol DeckMacHIDBridge <NSObject>
@optional
+ (BOOL)hidConnected;
+ (void)markHIDRequested;
+ (void)setHIDObserver:(void (^)(BOOL connected, uint16_t buttons,
                                 int16_t lx, int16_t ly, int16_t rx, int16_t ry,
                                 uint8_t lt, uint8_t rt))observer;
+ (void)readHIDState:(void (^)(BOOL connected, uint16_t buttons,
                               int16_t lx, int16_t ly, int16_t rx, int16_t ry,
                               uint8_t lt, uint8_t rt))handler;
@end

typedef struct DeckHIDSample {
    BOOL connected;
    uint16_t buttons;
    int16_t lx;
    int16_t ly;
    int16_t rx;
    int16_t ry;
    uint8_t lt;
    uint8_t rt;
} DeckHIDSample;

static const uint32_t kDeckXboxVendorID = 0x045Eu;
static const uint32_t kDeckXboxProductID = 0x028Eu;
static const uint32_t kDeckXboxVersion = 0u;
enum { kDeckHIDElementCount = 22 };

static const uint16_t kDeckXboxButtonMasks[15] = {
    0x1000u, // b0: A
    0x2000u, // b1: B
    0x4000u, // b2: X
    0x8000u, // b3: Y
    0x0100u, // b4: LB
    0x0200u, // b5: RB
    0x0040u, // b6: L3
    0x0080u, // b7: R3
    0x0010u, // b8: Start (Menu)
    0x0020u, // b9: Back (Options)
    0x0400u, // b10: Guide (Home)
    0x0001u, // b11: D-pad Up
    0x0002u, // b12: D-pad Down
    0x0004u, // b13: D-pad Left
    0x0008u, // b14: D-pad Right
};

static int32_t deckClampNegAxis(int16_t value) {
    int32_t negated = -(int32_t)value;
    if (negated > 32767) return 32767;
    if (negated < -32767) return -32767;
    return negated;
}

static int32_t deckClampAxis(int16_t value) {
    int32_t v = (int32_t)value;
    if (v > 32767) return 32767;
    if (v < -32767) return -32767;
    return v;
}

static int32_t deckHatValue(uint16_t buttons) {
    BOOL up = (buttons & 0x0001u) && !(buttons & 0x0002u);
    BOOL down = (buttons & 0x0002u) && !(buttons & 0x0001u);
    BOOL left = (buttons & 0x0004u) && !(buttons & 0x0008u);
    BOOL right = (buttons & 0x0008u) && !(buttons & 0x0004u);
    if (up && right) return 1;
    if (down && right) return 3;
    if (down && left) return 5;
    if (up && left) return 7;
    if (up) return 0;
    if (right) return 2;
    if (down) return 4;
    if (left) return 6;
    return 8;
}

static void deckEncodeElements(DeckHIDSample s, int32_t outValues[kDeckHIDElementCount]) {
    outValues[0] = deckClampAxis(s.lx);      // 0x30 X
    outValues[1] = deckClampNegAxis(s.ly);   // 0x31 Y (HID: -UP / +DOWN)
    outValues[2] = (int32_t)s.lt;            // 0x32 Z (left trigger 0..255)
    outValues[3] = deckClampAxis(s.rx);      // 0x33 Rx
    outValues[4] = deckClampNegAxis(s.ry);   // 0x34 Ry (HID: -UP / +DOWN)
    outValues[5] = (int32_t)s.rt;            // 0x35 Rz (right trigger 0..255)
    for (int i = 0; i < 15; i++) {
        outValues[6 + i] = (s.buttons & kDeckXboxButtonMasks[i]) ? 1 : 0;
    }
    outValues[21] = deckHatValue(s.buttons); // 0x39 Hat Switch (0..7, 8=center)
}

@class DeckHIDDevice;
@class DeckHIDManager;

@interface DeckHIDElement : NSObject {
@public
    __weak DeckHIDDevice *_device;
    uint32_t _type;
    uint32_t _usagePage;
    uint32_t _usage;
    uint32_t _cookie;
    CFIndex _logicalMin;
    CFIndex _logicalMax;
}
@end
@implementation DeckHIDElement
@end

@interface DeckHIDValue : NSObject {
@public
    DeckHIDElement *_element;
    int32_t _rawValue; // 4-byte little-endian storage (length MUST be < 5 for libYoYoGamepad)
    uint64_t _timestamp;
}
- (instancetype)initWithElement:(DeckHIDElement *)element value:(int32_t)value timestamp:(uint64_t)ts;
@end
@implementation DeckHIDValue
- (instancetype)initWithElement:(DeckHIDElement *)element value:(int32_t)value timestamp:(uint64_t)ts {
    if ((self = [super init])) {
        _element = element;
        _rawValue = value;
        _timestamp = ts;
    }
    return self;
}
@end

@interface DeckHIDDevice : NSObject {
@public
    __weak DeckHIDManager *_manager;
    NSDictionary<NSString *, id> *_properties;
    NSArray<DeckHIDElement *> *_elements;
    NSMutableArray<DeckHIDValue *> *_values;
    int32_t _lastValues[kDeckHIDElementCount];
    BOOL _hasInitialValues;
    NSLock *_lock;
    IOHIDValueCallback _inputValueCallback;
    void *_inputValueContext;
    IOHIDCallback _removalCallback;
    void *_removalContext;
    CFRunLoopRef _runLoop;
    CFStringRef _runLoopMode;
}
- (instancetype)initWithManager:(DeckHIDManager *)manager;
- (void)applySample:(DeckHIDSample)sample forceReset:(BOOL)forceReset emitChanges:(BOOL)emit
    outChangedValues:(NSMutableArray<DeckHIDValue *> **)outValues;
- (void)clearRunLoop;
@end

@implementation DeckHIDDevice

- (instancetype)initWithManager:(DeckHIDManager *)manager {
    if ((self = [super init])) {
        _manager = manager;
        _lock = [NSLock new];
        _properties = @{
            @"VendorID": @(kDeckXboxVendorID),
            @"ProductID": @(kDeckXboxProductID),
            @"VersionNumber": @(kDeckXboxVersion),
            @"Transport": @"USB",
            @"Product": @"Xbox 360 Controller",
            @"Manufacturer": @"Microsoft",
            @"PrimaryUsagePage": @(1u),
            @"PrimaryUsage": @(5u),
            @"DeviceUsagePairs": @[@{@"DeviceUsagePage": @(1u), @"DeviceUsage": @(5u)}],
            @"LocationID": @(0x14100000u),
            @"SerialNumber": @"GLADIOS-XBOX-0",
            @"Built-In": @NO,
            @"UniqueID": @(0x474C4144u),
        };
        NSMutableArray<DeckHIDElement *> *elements = [NSMutableArray arrayWithCapacity:kDeckHIDElementCount];
        NSMutableArray<DeckHIDValue *> *values = [NSMutableArray arrayWithCapacity:kDeckHIDElementCount];
        uint64_t now = mach_absolute_time();

        const struct {
            uint32_t usage;
            CFIndex lmin;
            CFIndex lmax;
        } axes[6] = {
            {0x30u, -32767, 32767}, // X
            {0x31u, -32767, 32767}, // Y
            {0x32u, 0, 255},        // Z (LT)
            {0x33u, -32767, 32767}, // Rx
            {0x34u, -32767, 32767}, // Ry
            {0x35u, 0, 255},        // Rz (RT)
        };
        uint32_t cookie = 1;
        for (int i = 0; i < 6; i++) {
            DeckHIDElement *e = [DeckHIDElement new];
            e->_device = self;
            e->_type = kIOHIDElementTypeInput_Misc;
            e->_usagePage = 1u;
            e->_usage = axes[i].usage;
            e->_cookie = cookie++;
            e->_logicalMin = axes[i].lmin;
            e->_logicalMax = axes[i].lmax;
            [elements addObject:e];
            [values addObject:[[DeckHIDValue alloc] initWithElement:e value:0 timestamp:now]];
            _lastValues[i] = 0;
        }
        for (int i = 0; i < 15; i++) {
            DeckHIDElement *e = [DeckHIDElement new];
            e->_device = self;
            e->_type = kIOHIDElementTypeInput_Button;
            e->_usagePage = 9u;
            e->_usage = (uint32_t)(i + 1);
            e->_cookie = cookie++;
            e->_logicalMin = 0;
            e->_logicalMax = 1;
            [elements addObject:e];
            [values addObject:[[DeckHIDValue alloc] initWithElement:e value:0 timestamp:now]];
            _lastValues[6 + i] = 0;
        }
        DeckHIDElement *hat = [DeckHIDElement new];
        hat->_device = self;
        hat->_type = kIOHIDElementTypeInput_Misc;
        hat->_usagePage = 1u;
        hat->_usage = 0x39u;
        hat->_cookie = cookie++;
        hat->_logicalMin = 0;
        hat->_logicalMax = 7;
        [elements addObject:hat];
        [values addObject:[[DeckHIDValue alloc] initWithElement:hat value:8 timestamp:now]];
        _lastValues[21] = 8;

        _elements = [elements copy];
        _values = values;
    }
    return self;
}

- (void)applySample:(DeckHIDSample)sample forceReset:(BOOL)forceReset emitChanges:(BOOL)emit
   outChangedValues:(NSMutableArray<DeckHIDValue *> **)outValues {
    int32_t next[kDeckHIDElementCount];
    deckEncodeElements(sample, next);
    uint64_t now = mach_absolute_time();
    NSMutableArray<DeckHIDValue *> *changed = nil;
    [_lock lock];
    for (uint32_t i = 0; i < kDeckHIDElementCount; i++) {
        if (forceReset || !_hasInitialValues || next[i] != _lastValues[i]) {
            _lastValues[i] = next[i];
            DeckHIDValue *val = [[DeckHIDValue alloc] initWithElement:_elements[i] value:next[i] timestamp:now];
            _values[i] = val;
            if (emit) {
                if (!changed) changed = [NSMutableArray new];
                [changed addObject:val];
            }
        }
    }
    _hasInitialValues = YES;
    [_lock unlock];
    if (outValues) *outValues = changed;
}

- (void)clearRunLoop {
    [_lock lock];
    if (_runLoop) {
        CFRelease(_runLoop);
        _runLoop = NULL;
    }
    if (_runLoopMode) {
        CFRelease(_runLoopMode);
        _runLoopMode = NULL;
    }
    [_lock unlock];
}

- (void)dealloc {
    [self clearRunLoop];
}

@end

@interface DeckHIDManager : NSObject {
@public
    IOHIDManagerRef _realManager;
    DeckHIDDevice *_device;
    NSLock *_lock;
    BOOL _opened;
    BOOL _closed;
    BOOL _matchingSet;
    BOOL _matchesGamepad;
    BOOL _deliveredMatch;
    CFRunLoopRef _runLoop;
    CFStringRef _runLoopMode;
    IOHIDDeviceCallback _matchingCallback;
    void *_matchingContext;
    IOHIDDeviceCallback _removalCallback;
    void *_removalContext;
    IOHIDValueCallback _inputValueCallback;
    void *_inputValueContext;
}
- (instancetype)initWithRealManager:(IOHIDManagerRef)realManager;
- (void)scheduleMatchIfReady;
- (void)handleStateChange:(DeckHIDSample)sample;
- (void)closeInternal;
@end

static BOOL deckNumberEquals(id value, uint32_t expected) {
    if (![value isKindOfClass:NSNumber.class]) return NO;
    return [(NSNumber *)value unsignedIntValue] == expected;
}

static BOOL deckDictMatchesGamepad(NSDictionary *dict) {
    if (!dict || dict.count == 0) return YES;
    id vendor = dict[@"VendorID"];
    if (vendor && !deckNumberEquals(vendor, kDeckXboxVendorID)) return NO;
    id product = dict[@"ProductID"];
    if (product && !deckNumberEquals(product, kDeckXboxProductID)) return NO;

    id usagePairs = dict[@"DeviceUsagePairs"];
    if ([usagePairs isKindOfClass:NSArray.class]) {
        BOOL anyPair = NO;
        for (id item in (NSArray *)usagePairs) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *pair = (NSDictionary *)item;
            id p = pair[@"DeviceUsagePage"] ?: pair[@"PrimaryUsagePage"];
            id u = pair[@"DeviceUsage"] ?: pair[@"PrimaryUsage"];
            BOOL pOk = !p || deckNumberEquals(p, 1u);
            BOOL uOk = !u || deckNumberEquals(u, 4u) || deckNumberEquals(u, 5u);
            if (pOk && uOk) {
                anyPair = YES;
                break;
            }
        }
        if (!anyPair) return NO;
    }

    id page = dict[@"DeviceUsagePage"] ?: dict[@"PrimaryUsagePage"];
    id usage = dict[@"DeviceUsage"] ?: dict[@"PrimaryUsage"];
    if (page && !deckNumberEquals(page, 1u)) return NO;
    if (usage && !deckNumberEquals(usage, 4u) && !deckNumberEquals(usage, 5u)) return NO;
    return YES;
}

static BOOL deckMultipleMatchesGamepad(CFArrayRef multiple) {
    if (!multiple) return YES;
    CFIndex count = CFArrayGetCount(multiple);
    if (count == 0) return YES;
    for (CFIndex i = 0; i < count; i++) {
        CFTypeRef item = CFArrayGetValueAtIndex(multiple, i);
        if (item && CFGetTypeID(item) == CFDictionaryGetTypeID()) {
            if (deckDictMatchesGamepad((__bridge NSDictionary *)item)) return YES;
        }
    }
    return NO;
}

static BOOL deckElementMatches(DeckHIDElement *el, NSDictionary *dict) {
    if (!dict || dict.count == 0) return YES;
    id page = dict[@"ElementUsagePage"] ?: dict[@"UsagePage"];
    if (page && !deckNumberEquals(page, el->_usagePage)) return NO;
    id usage = dict[@"ElementUsage"] ?: dict[@"Usage"];
    if (usage && !deckNumberEquals(usage, el->_usage)) return NO;
    id type = dict[@"ElementType"] ?: dict[@"Type"];
    if (type && !deckNumberEquals(type, el->_type)) return NO;
    id cookie = dict[@"ElementCookie"] ?: dict[@"Cookie"];
    if (cookie && !deckNumberEquals(cookie, el->_cookie)) return NO;
    return YES;
}

static CFStringRef deckRunLoopMode(CFStringRef mode) {
    if (!mode || CFEqual(mode, kCFRunLoopDefaultMode)) return kCFRunLoopCommonModes;
    return mode;
}

static Class<DeckMacHIDBridge> deckHIDBridgeClass(void);

static BOOL deckBridgeConnected(void) {
    Class<DeckMacHIDBridge> bridge = deckHIDBridgeClass();
    if (!bridge || ![bridge respondsToSelector:@selector(hidConnected)]) return NO;
    return [bridge hidConnected];
}

static DeckHIDSample deckBridgeReadSample(void) {
    __block DeckHIDSample sample = {0};
    Class<DeckMacHIDBridge> bridge = deckHIDBridgeClass();
    if (bridge && [bridge respondsToSelector:@selector(readHIDState:)]) {
        [bridge readHIDState:^(BOOL connected, uint16_t buttons,
                               int16_t lx, int16_t ly, int16_t rx, int16_t ry,
                               uint8_t lt, uint8_t rt) {
            sample.connected = connected;
            sample.buttons = buttons;
            sample.lx = lx;
            sample.ly = ly;
            sample.rx = rx;
            sample.ry = ry;
            sample.lt = lt;
            sample.rt = rt;
        }];
    }
    return sample;
}

static void deckBridgeMarkRequested(void) {
    Class<DeckMacHIDBridge> bridge = deckHIDBridgeClass();
    if (bridge && [bridge respondsToSelector:@selector(markHIDRequested)]) {
        [bridge markHIDRequested];
    }
}

static NSLock *deckHubLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

static NSHashTable<DeckHIDManager *> *deckHubManagers(void) {
    static NSHashTable<DeckHIDManager *> *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ table = [NSHashTable weakObjectsHashTable]; });
    return table;
}

static void deckHubDispatchSample(DeckHIDSample sample) {
    NSArray<DeckHIDManager *> *snapshot = nil;
    NSLock *lock = deckHubLock();
    [lock lock];
    snapshot = deckHubManagers().allObjects;
    [lock unlock];
    for (DeckHIDManager *manager in snapshot) {
        [manager handleStateChange:sample];
    }
}

static Class<DeckMacHIDBridge> deckHIDBridgeClass(void) {
    static Class observedClass = Nil;
    Class cls = NSClassFromString(@"DeckMacGamepad");
    if (!cls) return nil;
    NSLock *lock = deckHubLock();
    BOOL install = NO;
    [lock lock];
    if (observedClass != cls) {
        observedClass = cls;
        install = YES;
    }
    [lock unlock];
    if (install && [(id)cls respondsToSelector:@selector(setHIDObserver:)]) {
        [(Class<DeckMacHIDBridge>)cls setHIDObserver:^(BOOL connected, uint16_t buttons,
                                                      int16_t lx, int16_t ly, int16_t rx, int16_t ry,
                                                      uint8_t lt, uint8_t rt) {
            DeckHIDSample sample = {connected, buttons, lx, ly, rx, ry, lt, rt};
            deckHubDispatchSample(sample);
        }];
    }
    return (Class<DeckMacHIDBridge>)cls;
}

static void deckHubRegister(DeckHIDManager *manager) {
    (void)deckHIDBridgeClass();
    NSLock *lock = deckHubLock();
    [lock lock];
    [deckHubManagers() addObject:manager];
    [lock unlock];
}

static void deckHubUnregister(DeckHIDManager *manager) {
    NSLock *lock = deckHubLock();
    [lock lock];
    [deckHubManagers() removeObject:manager];
    [lock unlock];
}

@implementation DeckHIDManager

- (instancetype)initWithRealManager:(IOHIDManagerRef)realManager {
    if ((self = [super init])) {
        _realManager = realManager;
        _lock = [NSLock new];
        _matchesGamepad = YES;
        _device = [[DeckHIDDevice alloc] initWithManager:self];
    }
    return self;
}

- (void)scheduleMatchIfReady {
    CFRunLoopRef rl = NULL;
    CFStringRef mode = NULL;
    [_lock lock];
    BOOL ready = !_closed && _matchesGamepad && _runLoop && _matchingCallback && !_deliveredMatch;
    if (ready) {
        rl = (CFRunLoopRef)CFRetain(_runLoop);
        mode = (CFStringRef)CFRetain(deckRunLoopMode(_runLoopMode));
    }
    [_lock unlock];
    if (!ready || !deckBridgeConnected()) {
        if (rl) CFRelease(rl);
        if (mode) CFRelease(mode);
        return;
    }
    __weak DeckHIDManager *weakSelf = self;
    CFRunLoopPerformBlock(rl, mode, ^{
        DeckHIDManager *mgr = weakSelf;
        if (!mgr) return;
        if (!deckBridgeConnected()) return;
        IOHIDDeviceCallback cb = NULL;
        void *ctx = NULL;
        DeckHIDDevice *dev = nil;
        [mgr->_lock lock];
        if (!mgr->_closed && mgr->_matchesGamepad && !mgr->_deliveredMatch && mgr->_matchingCallback) {
            mgr->_deliveredMatch = YES;
            cb = mgr->_matchingCallback;
            ctx = mgr->_matchingContext;
            dev = mgr->_device;
        }
        [mgr->_lock unlock];
        if (!cb || !dev) return;
        DeckHIDSample initial = deckBridgeReadSample();
        [dev applySample:initial forceReset:YES emitChanges:NO outChangedValues:NULL];
        deckBridgeMarkRequested();
        cb(ctx, kIOReturnSuccess, (__bridge IOHIDManagerRef)mgr, (__bridge IOHIDDeviceRef)dev);
    });
    CFRunLoopWakeUp(rl);
    CFRelease(rl);
    CFRelease(mode);
}

- (void)handleStateChange:(DeckHIDSample)sample {
    if (!sample.connected) {
        BOOL wasDelivered = NO;
        CFRunLoopRef mgrRL = NULL;
        CFStringRef mgrMode = NULL;
        DeckHIDDevice *dev = nil;
        [_lock lock];
        if (!_closed && _deliveredMatch) {
            _deliveredMatch = NO;
            wasDelivered = YES;
            dev = _device;
            if (_runLoop) {
                mgrRL = (CFRunLoopRef)CFRetain(_runLoop);
                mgrMode = (CFStringRef)CFRetain(deckRunLoopMode(_runLoopMode));
            }
        }
        [_lock unlock];
        if (!wasDelivered || !dev) {
            if (mgrRL) CFRelease(mgrRL);
            if (mgrMode) CFRelease(mgrMode);
            return;
        }
        DeckHIDSample zero = {0};
        [dev applySample:zero forceReset:YES emitChanges:NO outChangedValues:NULL];

        CFRunLoopRef devRL = NULL;
        CFStringRef devMode = NULL;
        [dev->_lock lock];
        if (dev->_runLoop) {
            devRL = (CFRunLoopRef)CFRetain(dev->_runLoop);
            devMode = (CFStringRef)CFRetain(deckRunLoopMode(dev->_runLoopMode));
        }
        [dev->_lock unlock];

        CFRunLoopRef targetRL = devRL ?: mgrRL;
        CFStringRef targetMode = devRL ? devMode : mgrMode;
        if (targetRL) {
            __weak DeckHIDManager *weakSelf = self;
            CFRunLoopPerformBlock(targetRL, targetMode, ^{
                DeckHIDManager *mgr = weakSelf;
                if (!mgr) return;
                DeckHIDDevice *device = mgr->_device;
                IOHIDCallback devCB = NULL;
                void *devCtx = NULL;
                [device->_lock lock];
                devCB = device->_removalCallback;
                devCtx = device->_removalContext;
                [device->_lock unlock];

                IOHIDDeviceCallback mgrCB = NULL;
                void *mgrCtx = NULL;
                [mgr->_lock lock];
                mgrCB = mgr->_removalCallback;
                mgrCtx = mgr->_removalContext;
                [mgr->_lock unlock];

                if (devCB) devCB(devCtx, kIOReturnSuccess, (__bridge IOHIDDeviceRef)device);
                if (mgrCB) mgrCB(mgrCtx, kIOReturnSuccess, (__bridge IOHIDManagerRef)mgr, (__bridge IOHIDDeviceRef)device);
            });
            CFRunLoopWakeUp(targetRL);
        }
        if (devRL) CFRelease(devRL);
        if (devMode) CFRelease(devMode);
        if (mgrRL) CFRelease(mgrRL);
        if (mgrMode) CFRelease(mgrMode);
        return;
    }

    BOOL delivered = NO;
    DeckHIDDevice *dev = nil;
    CFRunLoopRef mgrRL = NULL;
    CFStringRef mgrMode = NULL;
    [_lock lock];
    if (!_closed && _matchesGamepad) {
        delivered = _deliveredMatch;
        dev = _device;
        if (_runLoop) {
            mgrRL = (CFRunLoopRef)CFRetain(_runLoop);
            mgrMode = (CFStringRef)CFRetain(deckRunLoopMode(_runLoopMode));
        }
    }
    [_lock unlock];

    if (!delivered) {
        if (mgrRL) CFRelease(mgrRL);
        if (mgrMode) CFRelease(mgrMode);
        [self scheduleMatchIfReady];
        return;
    }
    if (!dev) {
        if (mgrRL) CFRelease(mgrRL);
        if (mgrMode) CFRelease(mgrMode);
        return;
    }

    NSMutableArray<DeckHIDValue *> *changed = nil;
    [dev applySample:sample forceReset:NO emitChanges:YES outChangedValues:&changed];
    if (!changed.count) {
        if (mgrRL) CFRelease(mgrRL);
        if (mgrMode) CFRelease(mgrMode);
        return;
    }

    CFRunLoopRef devRL = NULL;
    CFStringRef devMode = NULL;
    [dev->_lock lock];
    if (dev->_runLoop) {
        devRL = (CFRunLoopRef)CFRetain(dev->_runLoop);
        devMode = (CFStringRef)CFRetain(deckRunLoopMode(dev->_runLoopMode));
    }
    [dev->_lock unlock];

    CFRunLoopRef targetRL = devRL ?: mgrRL;
    CFStringRef targetMode = devRL ? devMode : mgrMode;
    if (targetRL) {
        __weak DeckHIDManager *weakSelf = self;
        CFRunLoopPerformBlock(targetRL, targetMode, ^{
            DeckHIDManager *mgr = weakSelf;
            if (!mgr) return;
            BOOL active = NO;
            IOHIDValueCallback mgrCB = NULL;
            void *mgrCtx = NULL;
            DeckHIDDevice *device = nil;
            [mgr->_lock lock];
            active = !mgr->_closed && mgr->_deliveredMatch;
            mgrCB = mgr->_inputValueCallback;
            mgrCtx = mgr->_inputValueContext;
            device = mgr->_device;
            [mgr->_lock unlock];
            if (!active || !device) return;

            IOHIDValueCallback devCB = NULL;
            void *devCtx = NULL;
            [device->_lock lock];
            devCB = device->_inputValueCallback;
            devCtx = device->_inputValueContext;
            [device->_lock unlock];

            for (DeckHIDValue *val in changed) {
                if (devCB) devCB(devCtx, kIOReturnSuccess, (__bridge IOHIDDeviceRef)device, (__bridge IOHIDValueRef)val);
                if (mgrCB) mgrCB(mgrCtx, kIOReturnSuccess, (__bridge IOHIDManagerRef)mgr, (__bridge IOHIDValueRef)val);
            }
        });
        CFRunLoopWakeUp(targetRL);
    }
    if (devRL) CFRelease(devRL);
    if (devMode) CFRelease(devMode);
    if (mgrRL) CFRelease(mgrRL);
    if (mgrMode) CFRelease(mgrMode);
}

- (void)closeInternal {
    [_lock lock];
    _closed = YES;
    _deliveredMatch = NO;
    _matchingCallback = NULL;
    _matchingContext = NULL;
    _removalCallback = NULL;
    _removalContext = NULL;
    _inputValueCallback = NULL;
    _inputValueContext = NULL;
    if (_runLoop) {
        CFRelease(_runLoop);
        _runLoop = NULL;
    }
    if (_runLoopMode) {
        CFRelease(_runLoopMode);
        _runLoopMode = NULL;
    }
    [_lock unlock];
    [_device clearRunLoop];
    deckHubUnregister(self);
}

- (void)dealloc {
    [self closeInternal];
    if (_realManager) {
        DECK_HID_REAL(IOHIDManagerClose);
        if (real_IOHIDManagerClose) (void)real_IOHIDManagerClose(_realManager, 0);
        CFRelease(_realManager);
        _realManager = NULL;
    }
}

@end

static DeckHIDManager *deckAsManager(IOHIDManagerRef ref) {
    if (!ref) return nil;
    id obj = (__bridge id)ref;
    return [obj isKindOfClass:DeckHIDManager.class] ? (DeckHIDManager *)obj : nil;
}

static DeckHIDDevice *deckAsDevice(IOHIDDeviceRef ref) {
    if (!ref) return nil;
    id obj = (__bridge id)ref;
    return [obj isKindOfClass:DeckHIDDevice.class] ? (DeckHIDDevice *)obj : nil;
}

static DeckHIDElement *deckAsElement(IOHIDElementRef ref) {
    if (!ref) return nil;
    id obj = (__bridge id)ref;
    return [obj isKindOfClass:DeckHIDElement.class] ? (DeckHIDElement *)obj : nil;
}

static DeckHIDValue *deckAsValue(IOHIDValueRef ref) {
    if (!ref) return nil;
    id obj = (__bridge id)ref;
    return [obj isKindOfClass:DeckHIDValue.class] ? (DeckHIDValue *)obj : nil;
}

// MARK: - IOHIDManager

IOHIDManagerRef IOHIDManagerCreate(CFAllocatorRef allocator, IOOptionBits options) {
    DECK_HID_REAL(IOHIDManagerCreate);
    IOHIDManagerRef real = real_IOHIDManagerCreate ? real_IOHIDManagerCreate(allocator, options) : NULL;
    DeckHIDManager *manager = [[DeckHIDManager alloc] initWithRealManager:real];
    deckHubRegister(manager);
    return (__bridge_retained IOHIDManagerRef)manager;
}

IOReturn IOHIDManagerOpen(IOHIDManagerRef manager, IOOptionBits options) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerOpen);
        return real_IOHIDManagerOpen ? real_IOHIDManagerOpen(manager, options) : kIOReturnBadArgument;
    }
    [mgr->_lock lock];
    mgr->_opened = YES;
    mgr->_closed = NO;
    IOHIDManagerRef real = mgr->_realManager;
    [mgr->_lock unlock];
    deckHubRegister(mgr);
    if (real) {
        DECK_HID_REAL(IOHIDManagerOpen);
        if (real_IOHIDManagerOpen) (void)real_IOHIDManagerOpen(real, options);
    }
    [mgr scheduleMatchIfReady];
    return kIOReturnSuccess;
}

IOReturn IOHIDManagerClose(IOHIDManagerRef manager, IOOptionBits options) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerClose);
        return real_IOHIDManagerClose ? real_IOHIDManagerClose(manager, options) : kIOReturnBadArgument;
    }
    IOHIDManagerRef real = mgr->_realManager;
    [mgr closeInternal];
    if (real) {
        DECK_HID_REAL(IOHIDManagerClose);
        if (real_IOHIDManagerClose) (void)real_IOHIDManagerClose(real, options);
    }
    return kIOReturnSuccess;
}

void IOHIDManagerScheduleWithRunLoop(IOHIDManagerRef manager, CFRunLoopRef runLoop, CFStringRef runLoopMode) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerScheduleWithRunLoop);
        if (real_IOHIDManagerScheduleWithRunLoop) real_IOHIDManagerScheduleWithRunLoop(manager, runLoop, runLoopMode);
        return;
    }
    [mgr->_lock lock];
    if (mgr->_runLoop) CFRelease(mgr->_runLoop);
    if (mgr->_runLoopMode) CFRelease(mgr->_runLoopMode);
    mgr->_runLoop = runLoop ? (CFRunLoopRef)CFRetain(runLoop) : NULL;
    mgr->_runLoopMode = runLoopMode ? (CFStringRef)CFRetain(runLoopMode) : NULL;
    IOHIDManagerRef real = mgr->_realManager;
    [mgr->_lock unlock];
    if (real && runLoop && runLoopMode) {
        DECK_HID_REAL(IOHIDManagerScheduleWithRunLoop);
        if (real_IOHIDManagerScheduleWithRunLoop) real_IOHIDManagerScheduleWithRunLoop(real, runLoop, runLoopMode);
    }
    [mgr scheduleMatchIfReady];
}

void IOHIDManagerUnscheduleFromRunLoop(IOHIDManagerRef manager, CFRunLoopRef runLoop, CFStringRef runLoopMode) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerUnscheduleFromRunLoop);
        if (real_IOHIDManagerUnscheduleFromRunLoop) real_IOHIDManagerUnscheduleFromRunLoop(manager, runLoop, runLoopMode);
        return;
    }
    [mgr->_lock lock];
    if (mgr->_runLoop && (!runLoop || mgr->_runLoop == runLoop)) {
        CFRelease(mgr->_runLoop);
        mgr->_runLoop = NULL;
    }
    if (mgr->_runLoopMode && (!runLoopMode || CFEqual(mgr->_runLoopMode, runLoopMode))) {
        CFRelease(mgr->_runLoopMode);
        mgr->_runLoopMode = NULL;
    }
    IOHIDManagerRef real = mgr->_realManager;
    [mgr->_lock unlock];
    if (real && runLoop && runLoopMode) {
        DECK_HID_REAL(IOHIDManagerUnscheduleFromRunLoop);
        if (real_IOHIDManagerUnscheduleFromRunLoop) real_IOHIDManagerUnscheduleFromRunLoop(real, runLoop, runLoopMode);
    }
}

void IOHIDManagerSetDeviceMatching(IOHIDManagerRef manager, CFDictionaryRef matching) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerSetDeviceMatching);
        if (real_IOHIDManagerSetDeviceMatching) real_IOHIDManagerSetDeviceMatching(manager, matching);
        return;
    }
    BOOL matches = deckDictMatchesGamepad((__bridge NSDictionary *)matching);
    [mgr->_lock lock];
    mgr->_matchingSet = YES;
    mgr->_matchesGamepad = matches;
    IOHIDManagerRef real = mgr->_realManager;
    [mgr->_lock unlock];
    if (real) {
        DECK_HID_REAL(IOHIDManagerSetDeviceMatching);
        if (real_IOHIDManagerSetDeviceMatching) real_IOHIDManagerSetDeviceMatching(real, matching);
    }
    [mgr scheduleMatchIfReady];
}

void IOHIDManagerSetDeviceMatchingMultiple(IOHIDManagerRef manager, CFArrayRef multiple) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerSetDeviceMatchingMultiple);
        if (real_IOHIDManagerSetDeviceMatchingMultiple) real_IOHIDManagerSetDeviceMatchingMultiple(manager, multiple);
        return;
    }
    BOOL matches = deckMultipleMatchesGamepad(multiple);
    [mgr->_lock lock];
    mgr->_matchingSet = YES;
    mgr->_matchesGamepad = matches;
    IOHIDManagerRef real = mgr->_realManager;
    [mgr->_lock unlock];
    if (real) {
        DECK_HID_REAL(IOHIDManagerSetDeviceMatchingMultiple);
        if (real_IOHIDManagerSetDeviceMatchingMultiple) real_IOHIDManagerSetDeviceMatchingMultiple(real, multiple);
    }
    [mgr scheduleMatchIfReady];
}

void IOHIDManagerRegisterDeviceMatchingCallback(IOHIDManagerRef manager, IOHIDDeviceCallback callback, void *context) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerRegisterDeviceMatchingCallback);
        if (real_IOHIDManagerRegisterDeviceMatchingCallback)
            real_IOHIDManagerRegisterDeviceMatchingCallback(manager, callback, context);
        return;
    }
    [mgr->_lock lock];
    mgr->_matchingCallback = callback;
    mgr->_matchingContext = context;
    IOHIDManagerRef real = mgr->_realManager;
    [mgr->_lock unlock];
    if (real) {
        DECK_HID_REAL(IOHIDManagerRegisterDeviceMatchingCallback);
        if (real_IOHIDManagerRegisterDeviceMatchingCallback)
            real_IOHIDManagerRegisterDeviceMatchingCallback(real, callback, context);
    }
    [mgr scheduleMatchIfReady];
}

void IOHIDManagerRegisterDeviceRemovalCallback(IOHIDManagerRef manager, IOHIDDeviceCallback callback, void *context) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerRegisterDeviceRemovalCallback);
        if (real_IOHIDManagerRegisterDeviceRemovalCallback)
            real_IOHIDManagerRegisterDeviceRemovalCallback(manager, callback, context);
        return;
    }
    [mgr->_lock lock];
    mgr->_removalCallback = callback;
    mgr->_removalContext = context;
    IOHIDManagerRef real = mgr->_realManager;
    [mgr->_lock unlock];
    if (real) {
        DECK_HID_REAL(IOHIDManagerRegisterDeviceRemovalCallback);
        if (real_IOHIDManagerRegisterDeviceRemovalCallback)
            real_IOHIDManagerRegisterDeviceRemovalCallback(real, callback, context);
    }
}

void IOHIDManagerRegisterInputValueCallback(IOHIDManagerRef manager, IOHIDValueCallback callback, void *context) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerRegisterInputValueCallback);
        if (real_IOHIDManagerRegisterInputValueCallback)
            real_IOHIDManagerRegisterInputValueCallback(manager, callback, context);
        return;
    }
    [mgr->_lock lock];
    mgr->_inputValueCallback = callback;
    mgr->_inputValueContext = context;
    IOHIDManagerRef real = mgr->_realManager;
    [mgr->_lock unlock];
    if (real) {
        DECK_HID_REAL(IOHIDManagerRegisterInputValueCallback);
        if (real_IOHIDManagerRegisterInputValueCallback)
            real_IOHIDManagerRegisterInputValueCallback(real, callback, context);
    }
}

CFSetRef IOHIDManagerCopyDevices(IOHIDManagerRef manager) {
    DeckHIDManager *mgr = deckAsManager(manager);
    if (!mgr) {
        DECK_HID_REAL(IOHIDManagerCopyDevices);
        return real_IOHIDManagerCopyDevices ? real_IOHIDManagerCopyDevices(manager) : NULL;
    }
    NSMutableSet *result = [NSMutableSet new];
    [mgr->_lock lock];
    BOOL includeVirtual = !mgr->_closed && mgr->_matchesGamepad;
    DeckHIDDevice *dev = mgr->_device;
    IOHIDManagerRef real = mgr->_realManager;
    [mgr->_lock unlock];

    if (includeVirtual && dev && deckBridgeConnected()) {
        DeckHIDSample sample = deckBridgeReadSample();
        [dev applySample:sample forceReset:NO emitChanges:NO outChangedValues:NULL];
        deckBridgeMarkRequested();
        [result addObject:dev];
    }
    if (real) {
        DECK_HID_REAL(IOHIDManagerCopyDevices);
        if (real_IOHIDManagerCopyDevices) {
            CFSetRef realSet = real_IOHIDManagerCopyDevices(real);
            if (realSet) {
                [result unionSet:(__bridge NSSet *)realSet];
                CFRelease(realSet);
            }
        }
    }
    if (!result.count) return NULL;
    return (__bridge_retained CFSetRef)[result copy];
}

// MARK: - IOHIDDevice

IOReturn IOHIDDeviceOpen(IOHIDDeviceRef device, IOOptionBits options) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceOpen);
        return real_IOHIDDeviceOpen ? real_IOHIDDeviceOpen(device, options) : kIOReturnBadArgument;
    }
    return kIOReturnSuccess;
}

IOReturn IOHIDDeviceClose(IOHIDDeviceRef device, IOOptionBits options) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceClose);
        return real_IOHIDDeviceClose ? real_IOHIDDeviceClose(device, options) : kIOReturnBadArgument;
    }
    return kIOReturnSuccess;
}

CFTypeRef IOHIDDeviceGetProperty(IOHIDDeviceRef device, CFStringRef key) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceGetProperty);
        return real_IOHIDDeviceGetProperty ? real_IOHIDDeviceGetProperty(device, key) : NULL;
    }
    if (!key) return NULL;
    return (__bridge CFTypeRef)dev->_properties[(__bridge NSString *)key];
}

Boolean IOHIDDeviceConformsTo(IOHIDDeviceRef device, uint32_t usagePage, uint32_t usage) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceConformsTo);
        return real_IOHIDDeviceConformsTo ? real_IOHIDDeviceConformsTo(device, usagePage, usage) : false;
    }
    return usagePage == 1u && (usage == 0u || usage == 4u || usage == 5u);
}

CFArrayRef IOHIDDeviceCopyMatchingElements(IOHIDDeviceRef device, CFDictionaryRef matching, IOOptionBits options) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceCopyMatchingElements);
        return real_IOHIDDeviceCopyMatchingElements ? real_IOHIDDeviceCopyMatchingElements(device, matching, options) : NULL;
    }
    NSDictionary *filter = (__bridge NSDictionary *)matching;
    if (!filter || filter.count == 0) {
        return (__bridge_retained CFArrayRef)dev->_elements;
    }
    NSMutableArray<DeckHIDElement *> *matched = [NSMutableArray new];
    for (DeckHIDElement *el in dev->_elements) {
        if (deckElementMatches(el, filter)) [matched addObject:el];
    }
    return (__bridge_retained CFArrayRef)[matched copy];
}

void IOHIDDeviceRegisterInputValueCallback(IOHIDDeviceRef device, IOHIDValueCallback callback, void *context) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceRegisterInputValueCallback);
        if (real_IOHIDDeviceRegisterInputValueCallback)
            real_IOHIDDeviceRegisterInputValueCallback(device, callback, context);
        return;
    }
    [dev->_lock lock];
    dev->_inputValueCallback = callback;
    dev->_inputValueContext = context;
    [dev->_lock unlock];
}

void IOHIDDeviceRegisterRemovalCallback(IOHIDDeviceRef device, IOHIDCallback callback, void *context) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceRegisterRemovalCallback);
        if (real_IOHIDDeviceRegisterRemovalCallback)
            real_IOHIDDeviceRegisterRemovalCallback(device, callback, context);
        return;
    }
    [dev->_lock lock];
    dev->_removalCallback = callback;
    dev->_removalContext = context;
    [dev->_lock unlock];
}

void IOHIDDeviceScheduleWithRunLoop(IOHIDDeviceRef device, CFRunLoopRef runLoop, CFStringRef runLoopMode) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceScheduleWithRunLoop);
        if (real_IOHIDDeviceScheduleWithRunLoop)
            real_IOHIDDeviceScheduleWithRunLoop(device, runLoop, runLoopMode);
        return;
    }
    [dev->_lock lock];
    if (dev->_runLoop) CFRelease(dev->_runLoop);
    if (dev->_runLoopMode) CFRelease(dev->_runLoopMode);
    dev->_runLoop = runLoop ? (CFRunLoopRef)CFRetain(runLoop) : NULL;
    dev->_runLoopMode = runLoopMode ? (CFStringRef)CFRetain(runLoopMode) : NULL;
    [dev->_lock unlock];
}

void IOHIDDeviceUnscheduleFromRunLoop(IOHIDDeviceRef device, CFRunLoopRef runLoop, CFStringRef runLoopMode) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceUnscheduleFromRunLoop);
        if (real_IOHIDDeviceUnscheduleFromRunLoop)
            real_IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, runLoopMode);
        return;
    }
    [dev->_lock lock];
    if (dev->_runLoop && (!runLoop || dev->_runLoop == runLoop)) {
        CFRelease(dev->_runLoop);
        dev->_runLoop = NULL;
    }
    if (dev->_runLoopMode && (!runLoopMode || CFEqual(dev->_runLoopMode, runLoopMode))) {
        CFRelease(dev->_runLoopMode);
        dev->_runLoopMode = NULL;
    }
    [dev->_lock unlock];
}

IOReturn IOHIDDeviceGetValue(IOHIDDeviceRef device, IOHIDElementRef element, IOHIDValueRef *pValue) {
    DeckHIDDevice *dev = deckAsDevice(device);
    if (!dev) {
        DECK_HID_REAL(IOHIDDeviceGetValue);
        return real_IOHIDDeviceGetValue ? real_IOHIDDeviceGetValue(device, element, pValue) : kIOReturnBadArgument;
    }
    DeckHIDElement *el = deckAsElement(element);
    if (!el || !pValue || el->_cookie == 0 || el->_cookie > kDeckHIDElementCount) {
        return kIOReturnBadArgument;
    }
    uint32_t index = el->_cookie - 1u;
    [dev->_lock lock];
    DeckHIDValue *val = dev->_values[index];
    [dev->_lock unlock];
    // Per IOHIDDeviceGetValue contract, returned value is non-retained (owned by device).
    *pValue = (__bridge IOHIDValueRef)val;
    return kIOReturnSuccess;
}

// MARK: - IOHIDElement

IOHIDElementType IOHIDElementGetType(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetType);
        return real_IOHIDElementGetType ? real_IOHIDElementGetType(element) : 0;
    }
    return el->_type;
}

uint32_t IOHIDElementGetUsagePage(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetUsagePage);
        return real_IOHIDElementGetUsagePage ? real_IOHIDElementGetUsagePage(element) : 0;
    }
    return el->_usagePage;
}

uint32_t IOHIDElementGetUsage(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetUsage);
        return real_IOHIDElementGetUsage ? real_IOHIDElementGetUsage(element) : 0;
    }
    return el->_usage;
}

IOHIDElementCookie IOHIDElementGetCookie(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetCookie);
        return real_IOHIDElementGetCookie ? real_IOHIDElementGetCookie(element) : 0;
    }
    return el->_cookie;
}

CFIndex IOHIDElementGetLogicalMin(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetLogicalMin);
        return real_IOHIDElementGetLogicalMin ? real_IOHIDElementGetLogicalMin(element) : 0;
    }
    return el->_logicalMin;
}

CFIndex IOHIDElementGetLogicalMax(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetLogicalMax);
        return real_IOHIDElementGetLogicalMax ? real_IOHIDElementGetLogicalMax(element) : 0;
    }
    return el->_logicalMax;
}

CFIndex IOHIDElementGetPhysicalMin(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetPhysicalMin);
        return real_IOHIDElementGetPhysicalMin ? real_IOHIDElementGetPhysicalMin(element) : 0;
    }
    return el->_logicalMin;
}

CFIndex IOHIDElementGetPhysicalMax(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetPhysicalMax);
        return real_IOHIDElementGetPhysicalMax ? real_IOHIDElementGetPhysicalMax(element) : 0;
    }
    return el->_logicalMax;
}

CFArrayRef IOHIDElementGetChildren(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetChildren);
        return real_IOHIDElementGetChildren ? real_IOHIDElementGetChildren(element) : NULL;
    }
    return NULL;
}

IOHIDDeviceRef IOHIDElementGetDevice(IOHIDElementRef element) {
    DeckHIDElement *el = deckAsElement(element);
    if (!el) {
        DECK_HID_REAL(IOHIDElementGetDevice);
        return real_IOHIDElementGetDevice ? real_IOHIDElementGetDevice(element) : NULL;
    }
    return (__bridge IOHIDDeviceRef)el->_device;
}

// MARK: - IOHIDValue

IOHIDElementRef IOHIDValueGetElement(IOHIDValueRef value) {
    DeckHIDValue *val = deckAsValue(value);
    if (!val) {
        DECK_HID_REAL(IOHIDValueGetElement);
        return real_IOHIDValueGetElement ? real_IOHIDValueGetElement(value) : NULL;
    }
    return (__bridge IOHIDElementRef)val->_element;
}

CFIndex IOHIDValueGetIntegerValue(IOHIDValueRef value) {
    DeckHIDValue *val = deckAsValue(value);
    if (!val) {
        DECK_HID_REAL(IOHIDValueGetIntegerValue);
        return real_IOHIDValueGetIntegerValue ? real_IOHIDValueGetIntegerValue(value) : 0;
    }
    return (CFIndex)val->_rawValue;
}

CFIndex IOHIDValueGetLength(IOHIDValueRef value) {
    DeckHIDValue *val = deckAsValue(value);
    if (!val) {
        DECK_HID_REAL(IOHIDValueGetLength);
        return real_IOHIDValueGetLength ? real_IOHIDValueGetLength(value) : 0;
    }
    return (CFIndex)sizeof(val->_rawValue);
}

const uint8_t *IOHIDValueGetBytePtr(IOHIDValueRef value) {
    DeckHIDValue *val = deckAsValue(value);
    if (!val) {
        DECK_HID_REAL(IOHIDValueGetBytePtr);
        return real_IOHIDValueGetBytePtr ? real_IOHIDValueGetBytePtr(value) : NULL;
    }
    return (const uint8_t *)&val->_rawValue;
}

uint64_t IOHIDValueGetTimeStamp(IOHIDValueRef value) {
    DeckHIDValue *val = deckAsValue(value);
    if (!val) {
        DECK_HID_REAL(IOHIDValueGetTimeStamp);
        return real_IOHIDValueGetTimeStamp ? real_IOHIDValueGetTimeStamp(value) : 0;
    }
    return val->_timestamp;
}

double IOHIDValueGetScaledValue(IOHIDValueRef value, IOHIDValueScaleType type) {
    DeckHIDValue *val = deckAsValue(value);
    if (!val) {
        DECK_HID_REAL(IOHIDValueGetScaledValue);
        return real_IOHIDValueGetScaledValue ? real_IOHIDValueGetScaledValue(value, type) : 0.0;
    }
    if (type == kIOHIDValueScaleTypePhysical) return (double)val->_rawValue;
    DeckHIDElement *el = val->_element;
    if (!el || el->_logicalMax <= el->_logicalMin) return 0.0;
    double span = (double)(el->_logicalMax - el->_logicalMin);
    double t = ((double)val->_rawValue - (double)el->_logicalMin) / span;
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    return t * 2.0 - 1.0;
}

__attribute__((visibility("default")))
void DeckResetHID(void) {
    NSArray<DeckHIDManager *> *snapshot = nil;
    NSLock *lock = deckHubLock();
    [lock lock];
    snapshot = deckHubManagers().allObjects;
    [lock unlock];
    for (DeckHIDManager *manager in snapshot) {
        [manager closeInternal];
    }
}
