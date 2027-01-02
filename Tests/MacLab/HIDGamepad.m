// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <IOKit/hid/IOHIDLib.h>
#include <assert.h>
#include <dlfcn.h>
#include <math.h>
#include <stdint.h>
#include <string.h>

typedef void (^DeckHIDObserver)(BOOL connected, uint16_t buttons,
                                int16_t lx, int16_t ly, int16_t rx, int16_t ry,
                                uint8_t lt, uint8_t rt);

static BOOL fakeConnected = NO;
static uint16_t fakeButtons = 0;
static int16_t fakeLX = 0, fakeLY = 0, fakeRX = 0, fakeRY = 0;
static uint8_t fakeLT = 0, fakeRT = 0;
static int fakeRequested = 0;
static DeckHIDObserver fakeObserver = nil;

@interface DeckMacGamepad : NSObject
+ (BOOL)hidConnected;
+ (void)markHIDRequested;
+ (void)setHIDObserver:(DeckHIDObserver)observer;
+ (void)readHIDState:(DeckHIDObserver)handler;
@end

@implementation DeckMacGamepad
+ (BOOL)hidConnected { return fakeConnected; }
+ (void)markHIDRequested { fakeRequested++; }
+ (void)setHIDObserver:(DeckHIDObserver)observer { fakeObserver = [observer copy]; }
+ (void)readHIDState:(DeckHIDObserver)handler {
    if (handler) handler(fakeConnected, fakeButtons, fakeLX, fakeLY, fakeRX, fakeRY, fakeLT, fakeRT);
}
@end

static void pushState(BOOL connected, uint16_t buttons,
                      int16_t lx, int16_t ly, int16_t rx, int16_t ry,
                      uint8_t lt, uint8_t rt) {
    fakeConnected = connected;
    fakeButtons = buttons;
    fakeLX = lx; fakeLY = ly; fakeRX = rx; fakeRY = ry;
    fakeLT = lt; fakeRT = rt;
    if (fakeObserver) fakeObserver(connected, buttons, lx, ly, rx, ry, lt, rt);
}

typedef struct {
    int matches;
    int removals;
    int devRemovals;
    int values;
    int lastCookie;
    CFIndex lastInt;
    CFIndex lastLen;
    IOHIDDeviceRef lastDevice;
    int32_t seen[23];
    int seenCount[23];
} Tracker;

static IOHIDElementCookie (*pElCookie)(IOHIDElementRef);
static IOHIDElementType (*pElType)(IOHIDElementRef);
static uint32_t (*pElPage)(IOHIDElementRef);
static uint32_t (*pElUsage)(IOHIDElementRef);
static CFIndex (*pElMin)(IOHIDElementRef);
static CFIndex (*pElMax)(IOHIDElementRef);
static CFArrayRef (*pElChildren)(IOHIDElementRef);
static IOHIDDeviceRef (*pElDevice)(IOHIDElementRef);
static IOHIDElementRef (*pValEl)(IOHIDValueRef);
static CFIndex (*pValInt)(IOHIDValueRef);
static CFIndex (*pValLen)(IOHIDValueRef);
static const uint8_t *(*pValBytes)(IOHIDValueRef);
static uint64_t (*pValTS)(IOHIDValueRef);
static double (*pValScaled)(IOHIDValueRef, IOHIDValueScaleType);

static void onDevRemoval(void *ctx, IOReturn result, void *sender) {
    (void)result; (void)sender;
    ((Tracker *)ctx)->devRemovals++;
}

static void onValue(void *ctx, IOReturn result, void *sender, IOHIDValueRef value) {
    (void)result; (void)sender;
    Tracker *t = (Tracker *)ctx;
    IOHIDElementRef el = pValEl(value);
    assert(el);
    uint32_t cookie = pElCookie(el);
    assert(cookie >= 1 && cookie <= 22);
    CFIndex len = pValLen(value);
    assert(len == 4);
    const uint8_t *bytes = pValBytes(value);
    assert(bytes);
    int32_t le = 0;
    memcpy(&le, bytes, 4);
    CFIndex iv = pValInt(value);
    assert(le == (int32_t)iv);
    t->values++;
    t->lastCookie = (int)cookie;
    t->lastInt = iv;
    t->lastLen = len;
    t->seen[cookie] = (int32_t)iv;
    t->seenCount[cookie]++;
}

static void onMatch(void *ctx, IOReturn result, void *sender, IOHIDDeviceRef device) {
    (void)sender;
    assert(result == kIOReturnSuccess);
    Tracker *t = (Tracker *)ctx;
    t->matches++;
    t->lastDevice = device;
}

static void onRemoval(void *ctx, IOReturn result, void *sender, IOHIDDeviceRef device) {
    (void)result; (void)sender; (void)device;
    ((Tracker *)ctx)->removals++;
}

static void pump(void) {
    for (int i = 0; i < 4; i++) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
}

static IOHIDManagerRef (*pManagerCreate)(CFAllocatorRef, IOOptionBits);
static IOReturn (*pManagerOpen)(IOHIDManagerRef, IOOptionBits);
static IOReturn (*pManagerClose)(IOHIDManagerRef, IOOptionBits);
static void (*pManagerSchedule)(IOHIDManagerRef, CFRunLoopRef, CFStringRef);
static void (*pManagerUnschedule)(IOHIDManagerRef, CFRunLoopRef, CFStringRef);
static void (*pManagerSetMatch)(IOHIDManagerRef, CFDictionaryRef);
static void (*pManagerSetMatchMulti)(IOHIDManagerRef, CFArrayRef);
static void (*pManagerRegMatch)(IOHIDManagerRef, IOHIDDeviceCallback, void *);
static void (*pManagerRegRemove)(IOHIDManagerRef, IOHIDDeviceCallback, void *);
static void (*pManagerRegValue)(IOHIDManagerRef, IOHIDValueCallback, void *);
static CFSetRef (*pManagerCopyDevices)(IOHIDManagerRef);
static CFTypeRef (*pDevGetProp)(IOHIDDeviceRef, CFStringRef);
static Boolean (*pDevConforms)(IOHIDDeviceRef, uint32_t, uint32_t);
static CFArrayRef (*pDevCopyElements)(IOHIDDeviceRef, CFDictionaryRef, IOOptionBits);
static void (*pDevRegValue)(IOHIDDeviceRef, IOHIDValueCallback, void *);
static void (*pDevRegRemove)(IOHIDDeviceRef, IOHIDCallback, void *);
static IOReturn (*pDevGetValue)(IOHIDDeviceRef, IOHIDElementRef, IOHIDValueRef *);

static IOHIDDeviceRef findVirtualDevice(CFSetRef set) {
    if (!set) return NULL;
    CFIndex n = CFSetGetCount(set);
    const void *vals[32];
    if (n > 32) n = 32;
    CFSetGetValues(set, vals);
    for (CFIndex i = 0; i < n; i++) {
        IOHIDDeviceRef d = (IOHIDDeviceRef)vals[i];
        CFTypeRef prod = pDevGetProp(d, CFSTR("Product"));
        if (prod && CFGetTypeID(prod) == CFStringGetTypeID() &&
            CFEqual(prod, CFSTR("Xbox 360 Controller"))) {
            return d;
        }
    }
    return NULL;
}

static void onMatchHook(void *ctx, IOReturn result, void *sender, IOHIDDeviceRef device) {
    onMatch(ctx, result, sender, device);
    pDevRegValue(device, onValue, ctx);
    pDevRegRemove(device, onDevRemoval, ctx);
}

int main(void) {
    @autoreleasepool {
        void *lib = dlopen("./hid.dylib", RTLD_NOW | RTLD_LOCAL);
        assert(lib);
#define LOAD(var, sym) var = dlsym(lib, #sym); assert(var)
        LOAD(pManagerCreate, IOHIDManagerCreate);
        LOAD(pManagerOpen, IOHIDManagerOpen);
        LOAD(pManagerClose, IOHIDManagerClose);
        LOAD(pManagerSchedule, IOHIDManagerScheduleWithRunLoop);
        LOAD(pManagerUnschedule, IOHIDManagerUnscheduleFromRunLoop);
        LOAD(pManagerSetMatch, IOHIDManagerSetDeviceMatching);
        LOAD(pManagerSetMatchMulti, IOHIDManagerSetDeviceMatchingMultiple);
        LOAD(pManagerRegMatch, IOHIDManagerRegisterDeviceMatchingCallback);
        LOAD(pManagerRegRemove, IOHIDManagerRegisterDeviceRemovalCallback);
        LOAD(pManagerRegValue, IOHIDManagerRegisterInputValueCallback);
        LOAD(pManagerCopyDevices, IOHIDManagerCopyDevices);
        LOAD(pDevGetProp, IOHIDDeviceGetProperty);
        LOAD(pDevConforms, IOHIDDeviceConformsTo);
        LOAD(pDevCopyElements, IOHIDDeviceCopyMatchingElements);
        LOAD(pDevRegValue, IOHIDDeviceRegisterInputValueCallback);
        LOAD(pDevRegRemove, IOHIDDeviceRegisterRemovalCallback);
        LOAD(pDevGetValue, IOHIDDeviceGetValue);
        LOAD(pElCookie, IOHIDElementGetCookie);
        LOAD(pElType, IOHIDElementGetType);
        LOAD(pElPage, IOHIDElementGetUsagePage);
        LOAD(pElUsage, IOHIDElementGetUsage);
        LOAD(pElMin, IOHIDElementGetLogicalMin);
        LOAD(pElMax, IOHIDElementGetLogicalMax);
        LOAD(pElChildren, IOHIDElementGetChildren);
        LOAD(pElDevice, IOHIDElementGetDevice);
        LOAD(pValEl, IOHIDValueGetElement);
        LOAD(pValInt, IOHIDValueGetIntegerValue);
        LOAD(pValLen, IOHIDValueGetLength);
        LOAD(pValBytes, IOHIDValueGetBytePtr);
        LOAD(pValTS, IOHIDValueGetTimeStamp);
        LOAD(pValScaled, IOHIDValueGetScaledValue);
#undef LOAD
        // Suppress warnings from unused helper pointers when not calling directly
        (void)pManagerUnschedule; (void)pManagerRegValue; (void)pValEl; (void)pValInt;
        (void)pValLen; (void)pValBytes;

        // Matching filter tests with controller connected
        pushState(YES, 0, 0, 0, 0, 0, 0, 0);
        IOHIDManagerRef m = pManagerCreate(kCFAllocatorDefault, 0);
        assert(m && pManagerOpen(m, 0) == kIOReturnSuccess);

        // Reject keyboard (1,6) and mouse (1,2) and wrong VID
        pManagerSetMatch(m, (__bridge CFDictionaryRef)@{@"DeviceUsagePage": @1, @"DeviceUsage": @6});
        assert(findVirtualDevice(pManagerCopyDevices(m)) == NULL);
        pManagerSetMatch(m, (__bridge CFDictionaryRef)@{@"DeviceUsagePage": @1, @"DeviceUsage": @2});
        assert(findVirtualDevice(pManagerCopyDevices(m)) == NULL);
        pManagerSetMatch(m, (__bridge CFDictionaryRef)@{@"VendorID": @0x054C, @"ProductID": @0x0268});
        assert(findVirtualDevice(pManagerCopyDevices(m)) == NULL);

        // Accept NULL, (1,4), (1,5), and multiple [1/4, 1/5, 1/8]
        pManagerSetMatch(m, NULL);
        CFSetRef devs = pManagerCopyDevices(m);
        assert(devs && findVirtualDevice(devs) != NULL);
        CFRelease(devs);
        pManagerSetMatch(m, (__bridge CFDictionaryRef)@{@"DeviceUsagePage": @1, @"DeviceUsage": @4});
        devs = pManagerCopyDevices(m);
        assert(devs && findVirtualDevice(devs) != NULL);
        CFRelease(devs);
        pManagerSetMatch(m, (__bridge CFDictionaryRef)@{@"DeviceUsagePage": @1, @"DeviceUsage": @5});
        devs = pManagerCopyDevices(m);
        assert(devs && findVirtualDevice(devs) != NULL);
        CFRelease(devs);

        NSArray *multi = @[
            @{@"DeviceUsagePage": @1, @"DeviceUsage": @4},
            @{@"DeviceUsagePage": @1, @"DeviceUsage": @5},
            @{@"DeviceUsagePage": @1, @"DeviceUsage": @8},
        ];
        pManagerSetMatchMulti(m, (__bridge CFArrayRef)multi);

        // Verify libYoYoGamepad sequence: Create -> Open -> Schedule -> SetMatchMulti -> RegMatch -> RegRemove
        Tracker t1 = {0};
        pManagerSchedule(m, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        pManagerRegMatch(m, onMatchHook, &t1);
        pManagerRegRemove(m, onRemoval, &t1);
        pump();
        assert(t1.matches == 1 && t1.lastDevice != NULL);
        assert(fakeRequested >= 1);

        IOHIDDeviceRef d = t1.lastDevice;
        assert([(__bridge id)pDevGetProp(d, CFSTR("VendorID")) unsignedIntValue] == 0x045Eu);
        assert([(__bridge id)pDevGetProp(d, CFSTR("ProductID")) unsignedIntValue] == 0x028Eu);
        assert([(__bridge id)pDevGetProp(d, CFSTR("VersionNumber")) unsignedIntValue] == 0u);
        assert([(__bridge id)pDevGetProp(d, CFSTR("Transport")) isEqual:@"USB"]);
        assert([(__bridge id)pDevGetProp(d, CFSTR("Product")) isEqual:@"Xbox 360 Controller"]);
        assert([(__bridge id)pDevGetProp(d, CFSTR("Manufacturer")) isEqual:@"Microsoft"]);
        assert([(__bridge id)pDevGetProp(d, CFSTR("PrimaryUsagePage")) unsignedIntValue] == 1u);
        assert([(__bridge id)pDevGetProp(d, CFSTR("PrimaryUsage")) unsignedIntValue] == 5u);
        assert(pDevConforms(d, 1, 4) && pDevConforms(d, 1, 5) && !pDevConforms(d, 1, 6));

        CFArrayRef els = pDevCopyElements(d, NULL, 0);
        assert(els && CFArrayGetCount(els) == 22);
        IOHIDElementRef byCookie[23] = {0};
        for (CFIndex i = 0; i < 22; i++) {
            IOHIDElementRef e = (IOHIDElementRef)CFArrayGetValueAtIndex(els, i);
            uint32_t c = pElCookie(e);
            assert(c == (uint32_t)(i + 1));
            assert(pElDevice(e) == d);
            assert(pElChildren(e) == NULL);
            byCookie[c] = e;
        }
        assert(pElPage(byCookie[1]) == 1 && pElUsage(byCookie[1]) == 0x30 && pElMin(byCookie[1]) == -32767 && pElMax(byCookie[1]) == 32767);
        assert(pElPage(byCookie[2]) == 1 && pElUsage(byCookie[2]) == 0x31);
        assert(pElPage(byCookie[3]) == 1 && pElUsage(byCookie[3]) == 0x32 && pElMin(byCookie[3]) == 0 && pElMax(byCookie[3]) == 255);
        assert(pElPage(byCookie[7]) == 9 && pElUsage(byCookie[7]) == 1 && pElType(byCookie[7]) == kIOHIDElementTypeInput_Button);
        assert(pElPage(byCookie[22]) == 1 && pElUsage(byCookie[22]) == 0x39 && pElMin(byCookie[22]) == 0 && pElMax(byCookie[22]) == 7);

        // Filtered element query
        CFArrayRef btns = pDevCopyElements(d, (__bridge CFDictionaryRef)@{@"ElementUsagePage": @9}, 0);
        assert(btns && CFArrayGetCount(btns) == 15);
        CFRelease(btns);

        // Verify Y-axis negation (ly = +32767 UP -> -32767; ly = -32768 DOWN -> +32767) and triggers
        pushState(YES, 0x1000u /* A */ | 0x0010u /* Start */, 16000, 32767, -12000, -32768, 255, 128);
        pump();
        assert(t1.seen[1] == 16000);
        assert(t1.seen[2] == -32767);
        assert(t1.seen[3] == 255);
        assert(t1.seen[4] == -12000);
        assert(t1.seen[5] == 32767);
        assert(t1.seen[6] == 128);
        assert(t1.seen[7] == 1);  // b0 = A
        assert(t1.seen[15] == 1); // b8 = Start

        // Verify polling via IOHIDDeviceGetValue + scaled value + timestamp
        IOHIDValueRef polled = NULL;
        assert(pDevGetValue(d, byCookie[2], &polled) == kIOReturnSuccess && polled);
        assert(pValTS(polled) > 0);
        assert(fabs(pValScaled(polled, kIOHIDValueScaleTypePhysical) - (-32767.0)) < 1e-6);
        assert(fabs(pValScaled(polled, kIOHIDValueScaleTypeCalibrated) - (-1.0)) < 1e-4);
        assert(pDevGetValue(d, byCookie[3], &polled) == kIOReturnSuccess && polled);
        assert(fabs(pValScaled(polled, kIOHIDValueScaleTypeCalibrated) - 1.0) < 1e-4);

        // Verify all 8 hat directions + center 8
        const struct { uint16_t bits; int32_t hat; } hats[] = {
            {0x1, 0}, {0x9, 1}, {0x8, 2}, {0xA, 3}, {0x2, 4}, {0x6, 5}, {0x4, 6}, {0x5, 7}, {0x0, 8},
        };
        for (size_t i = 0; i < sizeof hats / sizeof *hats; i++) {
            pushState(YES, hats[i].bits, 0, 0, 0, 0, 0, 0);
            pump();
            assert(t1.seen[22] == hats[i].hat);
        }

        // Second independent manager must not clobber first manager's callbacks
        Tracker t2 = {0};
        IOHIDManagerRef m2 = pManagerCreate(kCFAllocatorDefault, 0);
        assert(pManagerOpen(m2, 0) == kIOReturnSuccess);
        pManagerSchedule(m2, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        pManagerSetMatch(m2, (__bridge CFDictionaryRef)@{@"DeviceUsagePage": @1, @"DeviceUsage": @5});
        pManagerRegMatch(m2, onMatchHook, &t2);
        pManagerRegRemove(m2, onRemoval, &t2);
        pump();
        assert(t2.matches == 1 && t2.lastDevice != d);
        pushState(YES, 0x2000u /* B */, 0, 0, 0, 0, 0, 0);
        pump();
        assert(t1.seen[8] == 1 && t2.seen[8] == 1);

        // Disconnect / GameController claim triggers removal callbacks and clears CopyDevices
        pushState(NO, 0, 0, 0, 0, 0, 0, 0);
        pump();
        assert(t1.removals == 1 && t1.devRemovals == 1);
        assert(t2.removals == 1 && t2.devRemovals == 1);
        assert(findVirtualDevice(pManagerCopyDevices(m)) == NULL);

        // Clean close + release
        CFRelease(els);
        assert(pManagerClose(m, 0) == kIOReturnSuccess);
        assert(pManagerClose(m2, 0) == kIOReturnSuccess);
        CFRelease(m);
        CFRelease(m2);
        puts("PASS: virtual Xbox 360 IOKit HID matching, 22 elements, Y negation, 8-way hat, polling, multi-manager and removal");
    }
    return 0;
}
