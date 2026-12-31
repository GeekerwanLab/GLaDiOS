// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// The actual translated sizing path, with a descriptor and a fake device.
// No Metal commands or memory allocations on a GPU.
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <assert.h>
#include "translation/Metal/StorageModes.h"
#include "StorageSizing.inc"
#include "Adapters/DeckHeapStorage.inc"

@interface SizingDevice : NSObject
@property(strong) MTLTextureDescriptor *texture;
@property MTLResourceOptions options;
@end
@implementation SizingDevice
- (MTLSizeAndAlign)heapTextureSizeAndAlignWithDescriptor:(MTLTextureDescriptor *)descriptor {
    _texture = descriptor;
    return (MTLSizeAndAlign){descriptor.width * descriptor.height, 64};
}
- (MTLSizeAndAlign)heapBufferSizeAndAlignWithLength:(NSUInteger)length options:(MTLResourceOptions)options {
    _options = options;
    return (MTLSizeAndAlign){length, 32};
}
@end

int main(void) {
    @autoreleasepool {
        SizingDevice *device = [SizingDevice new];
        DeckInstallHeapSizing(device.class);
        for (NSUInteger mode = 0; mode <= 3; ++mode) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor new];
            d.textureType = MTLTextureType3D;
            d.storageMode = (MTLStorageMode)mode;
            d.width = 8;
            d.height = 4;
            d.depth = 2;
            d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
            MTLSizeAndAlign cost = [device heapTextureSizeAndAlignWithDescriptor:d];
            assert(cost.size == 32 && cost.align == 64);
            assert((d == device.texture) == (mode != AKStorageManaged));
            assert(d.storageMode == mode && device.texture.storageMode == (mode == AKStorageManaged ? 0 : mode));
            assert(device.texture.depth == 2 && device.texture.textureType == MTLTextureType3D &&
                   device.texture.usage == d.usage);
            MTLResourceOptions flags = MTLResourceCPUCacheModeWriteCombined | MTLResourceHazardTrackingModeTracked;
            MTLResourceOptions options = flags | (mode << MTLResourceStorageModeShift);
            cost = [device heapBufferSizeAndAlignWithLength:1234 options:options];
            assert(cost.size == 1234 && cost.align == 32);
            assert(device.options == (mode == AKStorageManaged ? flags : options));
        }
        puts("PASS: Metal heap sizing and creation agree, descriptor and non-storage options preserved");
    }
}
