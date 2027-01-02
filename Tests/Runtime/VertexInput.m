// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdint.h>
#include <string.h>
#include "DeckVertexInput.h"

int main(void) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            puts("Vertex fetch skipped (no Metal device).");
            return 0;
        }
        NSString *source =
            @"#include <metal_stdlib>\nusing namespace metal;\n"
             "struct In { float3 p [[attribute(11)]]; uint id [[attribute(12)]]; };\n"
             "vertex void mainVS(In v [[stage_in]], uint i [[vertex_id]], "
             "device uint4 *o [[buffer(1)]]) { o[i] = uint4(as_type<uint3>(v.p), v.id); "
             "}";
        NSError *error = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:source options:nil error:&error];
        if (!lib) NSLog(@"%@", error);
        assert(lib);
        id<MTLFunction> vs = [lib newFunctionWithName:@"mainVS"];
        assert(vs);
        MTLVertexDescriptor *v = [MTLVertexDescriptor new];
        v.layouts[6].stride = 12;
        for (unsigned slot = 11; slot < 13; ++slot) {
            v.attributes[slot].format = MTLVertexFormatUInt;
            v.attributes[slot].bufferIndex = 6;
            v.attributes[slot].offset = (slot - 10) * 4;
        }
        uint32_t mask = (1u << 11) | (1u << 12);
        assert(!deck_vertex_input_bits(nil, v, mask));
        assert(!deck_vertex_input_bits(vs, v, 1u << 12));
        assert(!deck_vertex_input_bits(vs, v, 0));
        v.attributes[11].format = MTLVertexFormatUInt3;
        assert(!deck_vertex_input_bits(vs, v, mask));
        v.attributes[11].format = MTLVertexFormatUInt;
        assert(deck_vertex_input_bits(vs, v, mask) == 1);
        assert(!deck_vertex_input_bits(vs, v, mask));
        assert(v.attributes[11].format == MTLVertexFormatFloat);
        assert(v.attributes[12].format == MTLVertexFormatUInt);
        assert(v.attributes[11].bufferIndex == 6 && v.attributes[11].offset == 4);
        assert(v.attributes[12].offset == 8 && v.layouts[6].stride == 12);

        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
        p.vertexFunction = vs;
        p.vertexDescriptor = v;
        p.rasterizationEnabled = NO;
        id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:p error:&error];
        if (!pso) NSLog(@"%@", error);
        assert(pso);
        const uint32_t records[] = {9, 0x3fc00000, 0xffffffff, 8, 0xc1200000, 0x12345678};
        const uint32_t expected[] = {0x3fc00000, 0, 0, 0xffffffff, 0xc1200000, 0, 0, 0x12345678};
        id<MTLBuffer> output = [device newBufferWithLength:sizeof expected options:MTLResourceStorageModeShared];
        memset(output.contents, 0xcd, sizeof expected);
        id<MTLCommandQueue> q = [device newCommandQueue];
        id<MTLCommandBuffer> cb = [q commandBuffer];
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.renderTargetWidth = rp.renderTargetHeight = rp.defaultRasterSampleCount = 1;
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
        [e setRenderPipelineState:pso];
        [e setVertexBuffer:output offset:0 atIndex:1];
        [e setVertexBytes:records length:sizeof records atIndex:6];
        [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:2];
        [e endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        assert(cb.status == MTLCommandBufferStatusCompleted);
        assert(memcmp(output.contents, expected, sizeof expected) == 0);
        puts("Metal vertex fetch preserved scalar bits, zero fill, stride, and adjacent integer.");
    }
    return 0;
}
