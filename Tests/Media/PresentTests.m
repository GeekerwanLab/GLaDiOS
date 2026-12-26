/* SPDX-License-Identifier: GPL-3.0-only
 * Exercise DXMT's iOS presenter function constants against the restored Metal
 * source. Compare the raw RGB10A2 pixels before any display color transform. */
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <assert.h>
#include <stdio.h>

static void present(id<MTLDevice> gpu, id<MTLLibrary> library, NSUInteger scale)
{
    enum { width = 1024 };
    // Matched size, PQ conversion, shader tone map, sRGB, MSAA, gamma LUT.
    bool flags[] = {scale == 1, false, false, false, false, false};
    MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
    [values setConstantValues:flags type:MTLDataTypeBool withRange:NSMakeRange(0x100, 6)];
    NSError *error = nil;
    MTLRenderPipelineDescriptor *pipeline = [MTLRenderPipelineDescriptor new];
    pipeline.vertexFunction = [library newFunctionWithName:@"vs_present_quad"];
    pipeline.fragmentFunction = [library newFunctionWithName:@"fs_present_quad" constantValues:values error:&error];
    assert(pipeline.vertexFunction && pipeline.fragmentFunction && !error);
    pipeline.colorAttachments[0].pixelFormat = MTLPixelFormatRGB10A2Unorm;
    id<MTLRenderPipelineState> state = [gpu newRenderPipelineStateWithDescriptor:pipeline error:&error];
    assert(state && !error);
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGB10A2Unorm
                                                                                   width:width height:1 mipmapped:NO];
    desc.storageMode = MTLStorageModeShared;
    desc.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> src = [gpu newTextureWithDescriptor:desc];
    desc.width = width * scale;
    desc.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> dst = [gpu newTextureWithDescriptor:desc];
    assert(src && dst);
    uint32_t input[width], output[width * 2];
    for (uint32_t i = 0; i < width; ++i)
        input[i] = i | ((1023 - i) << 10) | (((i * 347) & 1023) << 20) | ((i & 3) << 30);
    [src replaceRegion:MTLRegionMake2D(0, 0, width, 1) mipmapLevel:0
             withBytes:input bytesPerRow:sizeof(input)];

    id<MTLCommandQueue> queue = [gpu newCommandQueue];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = dst;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [cb renderCommandEncoderWithDescriptor:pass];
    const float metadata[] = {1, 10000, 100};
    [encoder setRenderPipelineState:state];
    [encoder setFragmentTexture:src atIndex:0];
    [encoder setFragmentBytes:metadata length:sizeof(metadata) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    assert(cb.status == MTLCommandBufferStatusCompleted);
    [dst getBytes:output bytesPerRow:width*scale*sizeof(uint32_t)
       fromRegion:MTLRegionMake2D(0, 0, width * scale, 1) mipmapLevel:0];
    for (NSUInteger i = 0; i < width * scale; ++i) assert(output[i] == input[i/scale]);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        assert(argc == 2);
        id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
        id<MTLLibrary> library = [gpu newLibraryWithURL:url error:&error];
        assert(library && !error);
        present(gpu, library, 1);
        present(gpu, library, 2);
        puts("DXMT Metal present preserved all 1024 PQ codes at 1x and 2x");
    }
    return 0;
}
