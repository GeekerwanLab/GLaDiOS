// D24S8 and its X24 stencil view are macOS-only. Use the SDK's matching
// depth/stencil pair for GPU-only attachments, before descriptor validation.
static MTLPixelFormat DeckDepthFormat(MTLPixelFormat format) {
    switch ((NSUInteger)format) {
        case 255: return MTLPixelFormatDepth32Float_Stencil8;
        case 262: return MTLPixelFormatX32_Stencil8;
        default: return format;
    }
}

static void deckSetFormat(id object, SEL sel, MTLPixelFormat format) {
    typedef void (*Setter)(id, SEL, MTLPixelFormat);
    ((Setter)original(object, sel))(object, sel, DeckDepthFormat(format));
}

static id deckTexture2D(id cls, SEL sel, MTLPixelFormat format, NSUInteger width, NSUInteger height, BOOL mipmaps) {
    typedef id (*Factory)(id, SEL, MTLPixelFormat, NSUInteger, NSUInteger, BOOL);
    return ((Factory)original(cls, sel))(cls, sel, DeckDepthFormat(format), width, height, mipmaps);
}

static id deckDepthView(id object, SEL sel, MTLPixelFormat format) RETAINED;
static id deckDepthView(id object, SEL sel, MTLPixelFormat format) {
    return ((ViewFormat)original(object, sel))(object, sel, DeckDepthFormat(format));
}
static id deckDepthRange(id object, SEL sel, MTLPixelFormat format, MTLTextureType type,
                         NSRange levels, NSRange slices) RETAINED;
static id deckDepthRange(id object, SEL sel, MTLPixelFormat format, MTLTextureType type,
                         NSRange levels, NSRange slices) {
    return ((ViewRange)original(object, sel))(object, sel, DeckDepthFormat(format), type, levels, slices);
}

void DeckTrackDepthTexture(id<MTLTexture> texture) {
    if (texture.pixelFormat != MTLPixelFormatDepth32Float_Stencil8) return;
    Class cls = object_getClass(texture);
    hook(cls, @selector(newTextureViewWithPixelFormat:), (IMP)deckDepthView);
    hook(cls, @selector(newTextureViewWithPixelFormat:textureType:levels:slices:), (IMP)deckDepthRange);
}

void DeckInstallDepthFormats(void) {
    Class texture = object_getClass([MTLTextureDescriptor new]);
    Class pipeline = object_getClass([MTLRenderPipelineDescriptor new]);
    hook(texture, @selector(setPixelFormat:), (IMP)deckSetFormat);
    hook(object_getClass(MTLTextureDescriptor.class),
         @selector(texture2DDescriptorWithPixelFormat:width:height:mipmapped:), (IMP)deckTexture2D);
    hook(pipeline, @selector(setDepthAttachmentPixelFormat:), (IMP)deckSetFormat);
    hook(pipeline, @selector(setStencilAttachmentPixelFormat:), (IMP)deckSetFormat);
}
