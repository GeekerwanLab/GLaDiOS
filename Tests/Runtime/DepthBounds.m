// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <assert.h>
#include <math.h>
#define WINEMETAL_API
#include "winemetal.h"
#include "DeckDepthBounds.h"

int main(void) {
    @autoreleasepool {
        struct deck_depth_range r = deck_depth_range(NAN, NAN);
        assert(r.lo == 0 && r.hi == 0 && deck_depth_active(r));
        assert(!deck_depth_active(deck_depth_range(0, 1)));
        assert(!deck_depth_active(deck_depth_range(-INFINITY, INFINITY)));
        assert(!deck_depth_active(deck_depth_range(0.8f, 0.2f)));
        assert(deck_depth_reject(deck_depth_range(2, 1)));
        assert(deck_depth_reject(deck_depth_range(0.1f, NAN)));
        assert(!deck_depth_reject(deck_depth_range(NAN, 0.1f)));
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device || !deck_depth_api() || ![device supportsFamily:MTLGPUFamilyApple10]) {
            puts("Depth range checks passed. Metal draw skipped (requires Apple10 and macOS 26).");
            return 0;
        }
        // Depth stays at 0.5. Incoming fragments are at 0.9, which would
        // yield the opposite result if we compared against fragment depth.
        NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
            "vertex float4 vs(uint id [[vertex_id]]) {"
            "  return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0.9f, 1); }"
            "fragment float4 ps() {return float4(1);}";
        NSError *error = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:source options:nil error:&error];
        if (!lib) NSLog(@"%@", error);
        assert(lib);
        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
        p.vertexFunction = [lib newFunctionWithName:@"vs"];
        p.fragmentFunction = [lib newFunctionWithName:@"ps"];
        p.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        p.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:p error:&error];
        if (!pso) NSLog(@"%@", error);
        assert(pso);
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
            width:8 height:1 mipmapped:NO];
        td.storageMode = MTLStorageModeShared;
        td.usage = MTLTextureUsageRenderTarget;
        id<MTLTexture> color = [device newTextureWithDescriptor:td];
        td.pixelFormat = MTLPixelFormatDepth32Float;
        td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> depth = [device newTextureWithDescriptor:td];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = color;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.clearDepth = 0.5;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLCommandBuffer> buf = [queue commandBuffer];
        id<MTLRenderCommandEncoder> enc = [buf renderCommandEncoderWithDescriptor:pass];
        [enc setRenderPipelineState:pso];
        MTLDepthStencilDescriptor *ds = [MTLDepthStencilDescriptor new];
        ds.depthCompareFunction = MTLCompareFunctionAlways;
        ds.depthWriteEnabled = NO;
        id<MTLDepthStencilState> normal = [device newDepthStencilStateWithDescriptor:ds];
        ds.depthCompareFunction = MTLCompareFunctionNever;
        id<MTLDepthStencilState> reject = [device newDepthStencilStateWithDescriptor:ds];
        const struct deck_depth_range cases[] = {{0, 1}, {0.6f, 1}, {0, 0.4f}, {0.5f, 0.5f},
                                                {0.6f, 1}, {0, 1}, {0.8f, 0.2f}, {0.2f, 0.6f}};
        const uint32_t expected[] = {UINT32_MAX, 0, 0, UINT32_MAX, 0, UINT32_MAX, 0, UINT32_MAX};
        for (NSUInteger i = 0; i < 8; ++i) {
            struct deck_depth_range bounds = deck_depth_range(cases[i].lo, cases[i].hi);
            int inverted = deck_depth_reject(bounds);
            [enc setDepthStencilState:inverted ? reject : normal];
            struct deck_depth_command cmd = deck_depth_packet(inverted ? deck_depth_range(0, 1) : bounds);
            assert(cmd.base.type == DeckSetDepthBounds && cmd.base.next.ptr == NULL);
            deck_encode_depth(enc, &cmd);
            [enc setScissorRect:(MTLScissorRect){i, 0, 1, 1}];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [enc endEncoding];
        [buf commit];
        [buf waitUntilCompleted];
        assert(buf.status == MTLCommandBufferStatusCompleted);
        uint32_t pixels[8];
        [color getBytes:pixels bytesPerRow:sizeof pixels fromRegion:MTLRegionMake2D(0, 0, 8, 1) mipmapLevel:0];
        for (unsigned i = 0; i < 8; i++) {
            if (pixels[i] != expected[i]) fprintf(stderr, "depth pixel %u: %08x vs %08x\n", i, pixels[i], expected[i]);
            assert(pixels[i] == expected[i]);
        }
        puts("Depth bounds stored-depth, inclusive endpoints, inverted range and encoder reset passed.");
    }
    return 0;
}
