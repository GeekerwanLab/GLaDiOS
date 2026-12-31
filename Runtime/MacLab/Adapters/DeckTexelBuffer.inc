// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Stray falls back to packing typed buffers into rows on iPad, but its
// shipped Mac shaders still bind texture_buffer<T>. Keep the same backing
// bytes and offset. Do not change the device's advertised Mac feature sets.
static bool (*deckBufferGuest)(const void *, size_t);

void DeckEnableStrayBuffers(bool (*guest)(const void *, size_t)) {
    deckBufferGuest = guest;
}

// Only formats observed in Stray's linear vertex, skinning and light data.
static NSUInteger deckTexelBytes(MTLPixelFormat format) {
    switch (format) {
        case MTLPixelFormatR16Uint:
        case MTLPixelFormatR16Float:
            return 2;
        case MTLPixelFormatR32Uint:
        case MTLPixelFormatR32Sint:
        case MTLPixelFormatR32Float:
        case MTLPixelFormatRG16Float:
        case MTLPixelFormatRGBA8Unorm:
        case MTLPixelFormatRGBA8Snorm:
        case MTLPixelFormatRGBA8Uint:
            return 4;
        case MTLPixelFormatRG32Float:
        case MTLPixelFormatRGBA16Snorm:
        case MTLPixelFormatRGBA16Uint:
        case MTLPixelFormatRGBA16Float:
            return 8;
        case MTLPixelFormatRGBA32Float:
            return 16;
        default:
            return 0;
    }
}

static MTLTextureDescriptor *deckTypedView(id<MTLBuffer> buffer, MTLTextureDescriptor *d,
                                            NSUInteger offset, NSUInteger *rowBytes) {
    if (d.textureType != MTLTextureType2D || d.storageMode != MTLStorageModeShared ||
        d.mipmapLevelCount != 1 || d.arrayLength != 1 || d.sampleCount != 1 || d.depth != 1 ||
        (d.usage != MTLTextureUsageShaderRead && d.usage != (MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite)))
        return nil;
    NSUInteger bytes = deckTexelBytes(d.pixelFormat);
    NSUInteger stride = *rowBytes, length = buffer.length;
    // Reject padding, truncation and overflow before multiplying dimensions.
    if (!bytes || !stride || stride % bytes || stride / bytes != d.width || !d.height ||
        offset >= length || d.height > (length - offset) / stride) return nil;
    NSUInteger total = stride * d.height;
    NSUInteger alignment = [buffer.device minimumTextureBufferAlignmentForPixelFormat:d.pixelFormat];
    if (!alignment || offset % alignment || total % alignment) return nil;
    MTLTextureDescriptor *view = [d copy];
    view.textureType = MTLTextureTypeTextureBuffer;
    view.width = total / bytes;
    view.height = 1;
    *rowBytes = total;
    return view;
}

typedef id (*DeckBufferCreator)(id, SEL, MTLTextureDescriptor *, NSUInteger, NSUInteger) RETAINED;
static id deckBufferView(id<MTLBuffer> buffer, SEL sel, MTLTextureDescriptor *d,
                         NSUInteger offset, NSUInteger rowBytes) RETAINED;
static id deckBufferView(id<MTLBuffer> buffer, SEL sel, MTLTextureDescriptor *d,
                         NSUInteger offset, NSUInteger rowBytes) {
    if (deckBufferGuest && deckBufferGuest(__builtin_return_address(0), 1))
        d = deckTypedView(buffer, d, offset, &rowBytes) ?: d;
    return ((DeckBufferCreator)original(buffer, sel))(buffer, sel, d, offset, rowBytes);
}

void DeckTrackTexelBufferClass(Class cls) {
    if (deckBufferGuest) hook(cls, @selector(newTextureWithDescriptor:offset:bytesPerRow:), (IMP)deckBufferView);
}
