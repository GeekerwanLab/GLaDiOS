// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once

#import <Metal/Metal.h>

// A D3D vertex buffer may provide a single R32_UINT element to a float3
// signature. The shader sees the same 32 register bits and zeroes in y/z.
// Metal rejects an integer fetch for a float attribute. Keep the fetch
// exactly four bytes wide, including when another field immediately follows it.
static inline unsigned deck_vertex_input_bits(id<MTLFunction> vertex,
                                             MTLVertexDescriptor *layout,
                                             uint32_t unsignedScalars) {
    if (!unsignedScalars) return 0;
    unsigned fixed = 0;
    for (MTLVertexAttribute *input in vertex.vertexAttributes) {
        NSUInteger slot = input.attributeIndex;
        if (slot >= 31 || !(unsignedScalars & (1u << slot)) ||
            !input.active || input.attributeType != MTLDataTypeFloat3) continue;
        MTLVertexAttributeDescriptor *attribute = layout.attributes[slot];
        if (attribute.format != MTLVertexFormatUInt) continue;
        attribute.format = MTLVertexFormatFloat;
        fixed++;
    }
    return fixed;
}
