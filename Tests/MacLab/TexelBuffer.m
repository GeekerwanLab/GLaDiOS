// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Exercise both the descriptor translation and the shader's view of the data.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include <assert.h>
#define RETAINED __attribute__((ns_returns_retained))
@interface AKBCTextureInfo : NSObject
@end
@implementation AKBCTextureInfo
@end
#include "ReadbackHooks.inc"
#include "Adapters/DeckTexelBuffer.inc"

static bool fromGuest;
static bool guest(const void *caller, size_t size) {
    assert(caller && size == 1);
    return fromGuest;
}

@interface Buffer : NSObject
@property NSUInteger length, alignment, lastOffset, lastStride, calls;
@end
@implementation Buffer
- (id)device { return self; }
- (NSUInteger)minimumTextureBufferAlignmentForPixelFormat:(MTLPixelFormat)format {
    assert(deckTexelBytes(format));
    return _alignment;
}
- (id)newTextureWithDescriptor:(MTLTextureDescriptor *)d offset:(NSUInteger)offset bytesPerRow:(NSUInteger)stride {
    ++_calls;
    _lastOffset = offset;
    _lastStride = stride;
    return d;
}
@end
@interface SubBuffer : Buffer
@end
@implementation SubBuffer
@end

static void unchanged(Buffer *b, MTLTextureDescriptor *d, NSUInteger offset, NSUInteger stride) {
    NSUInteger before = b.calls;
    assert([b newTextureWithDescriptor:d offset:offset bytesPerRow:stride] == d);
    assert(b.calls == before + 1 && b.lastOffset == offset && b.lastStride == stride);
}

// A descriptor can look correct while the shader reads only the first row.
// Check the actual indices through a texture_buffer, including a nonzero offset.
static void checkGPU(void) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (![device supportsFamily:MTLGPUFamilyApple7]) return;
    MTLPixelFormat format = MTLPixelFormatR16Uint;
    NSUInteger row = MAX(32, [device minimumLinearTextureAlignmentForPixelFormat:format]);
    row = MAX(row, [device minimumTextureBufferAlignmentForPixelFormat:format]);
    NSUInteger offset = MAX(256, row), height = 1761, count = row * height / sizeof(uint16_t);
    id<MTLBuffer> data = [device newBufferWithLength:offset + row * height options:MTLResourceStorageModeShared];
    id<MTLBuffer> output = [device newBufferWithLength:count * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    assert(data && output);
    uint16_t *input = (uint16_t *)((uint8_t *)data.contents + offset);
    for (NSUInteger i = 0; i < count; ++i) input[i] = (uint16_t)(i * 13 + 77);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                    width:row / sizeof(uint16_t) height:height mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageShaderRead;
    DeckTrackTexelBufferClass(object_getClass(data));
    fromGuest = false;
    id<MTLTexture> host = [data newTextureWithDescriptor:d offset:offset bytesPerRow:row];
    assert(host && host.textureType == MTLTextureType2D);
    fromGuest = true;
    id<MTLTexture> view = [data newTextureWithDescriptor:d offset:offset bytesPerRow:row];
    fromGuest = false;
    assert(view.textureType == MTLTextureTypeTextureBuffer && view.width == count && d.height == height);
    NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
        "kernel void fetch(texture_buffer<ushort, access::read> in [[texture(0)]],"
        " device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = in.read(i).x; }";
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
    if (!library) NSLog(@"%@", error);
    assert(library);
    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:
        [library newFunctionWithName:@"fetch"] error:&error];
    assert(pipeline);
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    [encoder setTexture:view atIndex:0];
    [encoder setBuffer:output offset:0 atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [encoder endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    assert(commands.status == MTLCommandBufferStatusCompleted);
    uint32_t *result = output.contents;
    for (NSUInteger i = 0; i < count; ++i) assert(input[i] == result[i]);
    puts("PASS: Metal shader reads every row of a guest buffer view at a nonzero offset");
}

int main(void) {
    @autoreleasepool {
        Buffer *b = [SubBuffer new];
        b.length = 65536;
        b.alignment = 16;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR16Uint
                                                      width:16 height:1761 mipmapped:NO];
        d.storageMode = MTLStorageModeShared;
        d.usage = MTLTextureUsageShaderRead;
        IMP originalMethod = [b methodForSelector:@selector(newTextureWithDescriptor:offset:bytesPerRow:)];
        DeckTrackTexelBufferClass(Buffer.class);
        assert([b methodForSelector:@selector(newTextureWithDescriptor:offset:bytesPerRow:)] == originalMethod);
        DeckEnableStrayBuffers(guest);
        DeckTrackTexelBufferClass(Buffer.class);
        DeckTrackTexelBufferClass(Buffer.class);
        DeckTrackTexelBufferClass(SubBuffer.class);
        unchanged(b, d, 16, 32); // Same class, host caller.
        fromGuest = true;
        MTLTextureDescriptor *view = [b newTextureWithDescriptor:d offset:16 bytesPerRow:32];
        assert(view != d && view.textureType == MTLTextureTypeTextureBuffer);
        assert(view.width == 28176 && view.height == 1 && view.pixelFormat == d.pixelFormat);
        assert(b.lastOffset == 16 && b.lastStride == 56352 && view.usage == d.usage);
        assert(d.width == 16 && d.height == 1761 && d.textureType == MTLTextureType2D);
        unchanged(b, view, 16, 56352); // Already a buffer view.
        unchanged(b, d, 1, 32); // Unaligned offset.
        unchanged(b, d, 0, 48); // Padded rows.
        unchanged(b, d, 0, 31);
        unchanged(b, d, 0, 0);
        unchanged(b, d, NSUIntegerMax, 32);
        b.alignment = 0;
        unchanged(b, d, 0, 32);
        b.alignment = 16;
        b.length = 56351;
        unchanged(b, d, 0, 32);
        b.length = NSUIntegerMax;
        d.height = NSUIntegerMax;
        unchanged(b, d, 0, 32);
        d.height = 1;
        d.width = 3;
        d.pixelFormat = MTLPixelFormatRGBA16Float;
        unchanged(b, d, 0, 24); // Misaligned total.
        d.width = 4;
        d.usage |= MTLTextureUsageShaderWrite;
        for (NSNumber *format in @[@(MTLPixelFormatRGBA16Float), @(MTLPixelFormatRGBA8Uint),
                                   @(MTLPixelFormatRGBA32Float), @(MTLPixelFormatR32Uint)]) {
            d.pixelFormat = format.unsignedIntegerValue;
            NSUInteger stride = deckTexelBytes(d.pixelFormat) * 4;
            view = [b newTextureWithDescriptor:d offset:0 bytesPerRow:stride];
            assert(view.textureType == MTLTextureTypeTextureBuffer && view.width == 4 && view.height == 1);
            assert(view.usage == d.usage && view.storageMode == d.storageMode && b.lastStride == stride);
        }
        d.usage |= MTLTextureUsageRenderTarget;
        unchanged(b, d, 0, 16);
        d.usage = MTLTextureUsageShaderRead;
        d.mipmapLevelCount = 2;
        unchanged(b, d, 0, 16);
        d.mipmapLevelCount = 1;
        d.storageMode = MTLStorageModePrivate;
        unchanged(b, d, 0, 16);
        d.storageMode = MTLStorageModeShared;
        d.pixelFormat = MTLPixelFormatBGRA8Unorm;
        unchanged(b, d, 0, 16);
        puts("PASS: guest typed buffer views, inherited methods, checked layout and unchanged host calls");
        checkGPU();
    }
}
