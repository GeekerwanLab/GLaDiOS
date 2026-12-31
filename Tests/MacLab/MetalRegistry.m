// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Synthetic registry and driver. No I/O Registry enumeration or Metal device.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#import "GPUIdentity.h"
#include <assert.h>

static BOOL macIdentity = YES;
static BOOL isStandIn(io_registry_entry_t entry) { return entry == 41; }
static BOOL AKGPUIsMetalDevice(uint64_t identifier) { return identifier == 99; }
static kern_return_t testEntryID(io_registry_entry_t entry, uint64_t *identifier) {
    *identifier = entry == 1 ? 0 : entry == 4 ? 100 : 99;
    return entry == 2 ? KERN_FAILURE : KERN_SUCCESS;
}

@interface TestGPU : NSObject
@property(copy) NSString *name;
@end
@implementation TestGPU
@end
static TestGPU *gpu;
@interface TestDriver : NSObject
@property(copy) NSString *bundleIdentifier;
@property(copy) NSURL *executableURL;
@end
static TestDriver *driver;
@implementation TestDriver
+ (instancetype)bundleForClass:(Class)cls { assert(cls == gpu.class); return driver; }
@end

#define IORegistryEntryGetRegistryEntryID testEntryID
#define MTLCreateSystemDefaultDevice() ((id<MTLDevice>)gpu)
#define NSBundle TestDriver
#include "Adapters/DeckMetalRegistry.inc"
#undef NSBundle
#undef MTLCreateSystemDefaultDevice
#undef IORegistryEntryGetRegistryEntryID

int main(void) {
    @autoreleasepool {
        assert(!deckMetalEntry(3));
        DeckEnableStrayRegistry();
        assert(!deckMetalEntry(0) && !deckMetalEntry(1) && !deckMetalEntry(2));
        assert(deckMetalEntry(3) && !deckMetalEntry(4) && !deckMetalEntry(41));
        macIdentity = NO;
        assert(!deckMetalEntry(3));
        gpu = [TestGPU new];
        gpu.name = @"Apple Test GPU";
        driver = [TestDriver new];
        driver.executableURL = [NSURL fileURLWithPath:@"/Driver.bundle/MetalExample"];
        driver.bundleIdentifier = @"test.driver";
        NSMutableDictionary *info = [@{@"test":@123, @"IOMatchCategory":@"Mobile"} mutableCopy];
        deckMetalProperties((__bridge CFMutableDictionaryRef)info);
        assert([info[@"test"] intValue] == 123);
        assert([info[@"model"] isEqual:@"Apple Test"]);
        assert([info[@"IOMatchCategory"] isEqual:@"IOAccelerator"]);
        assert([info[@"MetalPluginName"] isEqual:@"MetalExample"]);
        assert([info[@"CFBundleIdentifier"] isEqual:@"test.driver"]);
        const uint32_t apple = 0x106b;
        assert([info[@"vendor-id"] isEqual:[NSData dataWithBytes:&apple length:4]]);
        puts("PASS: Metal registry only adapts the selected device with its own driver metadata");
    }
}
