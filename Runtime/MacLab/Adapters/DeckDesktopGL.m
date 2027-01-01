// SPDX-License-Identifier: GPL-3.0-only
// Cocoa window contexts use the ES drawable. Standalone CGL creation and
// legacy video textures remain unsupported.
#import <CoreVideo/CVReturn.h>
#import <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#import "AppKit.h"
#include "DeckRunnerGL.inc"

@interface NSOpenGLView : NSView
@property(nonatomic, strong) NSOpenGLContext *openGLContext;
@property(nonatomic, strong) NSOpenGLPixelFormat *pixelFormat;
@property(nonatomic) BOOL wantsBestResolutionOpenGLSurface;
@end
@implementation NSOpenGLView
- (instancetype)initWithFrame:(CGRect)frame pixelFormat:(NSOpenGLPixelFormat *)format {
    if ((self = [super initWithFrame:frame])) {
        self.openGLContext = [[NSOpenGLContext alloc] initWithFormat:format shareContext:nil];
        if (!_openGLContext) return nil;
    }
    return self;
}
- (void)setOpenGLContext:(NSOpenGLContext *)context {
    if (_openGLContext == context) return;
    if (_openGLContext.view == self) [_openGLContext clearDrawable];
    _openGLContext = context;
    if (context) {
        _pixelFormat = context.pixelFormat;
        context.view = self;
    }
}
- (void)clearGLContext { self.openGLContext = nil; }
- (void)update { [_openGLContext update]; }
- (void)reshape { [_openGLContext update]; }
- (void)prepareOpenGL {}
@end

enum { deckBadPixelFormat = 10002, deckBadContext = 10004, deckBadRenderer = 10003,
       deckBadDrawable = 10005, deckBadValue = 10008, deckBadEnumeration = 10010 };
int CGLChoosePixelFormat(const int32_t *attrs, void **out, int32_t *count) {
    if (out) *out = NULL;
    if (count) *count = 0;
    return deckBadPixelFormat;
}
int CGLCreateContext(void *format, void *share, void **out) {
    if (out) *out = NULL;
    DeckObserveService(DeckServiceOpenGL, 1);
    return deckBadPixelFormat;
}
int CGLQueryRendererInfo(uint32_t mask, void **out, int32_t *count) {
    if (out) *out = NULL;
    if (count) *count = 0;
    return deckBadRenderer;
}
int CGLDescribeRenderer(void *info, int index, int prop, int *out) {
    if (out) *out = 0;
    return deckBadRenderer;
}
int CGLDestroyContext(void *ctx) { return deckBadContext; }
int CGLDestroyPixelFormat(void *format) { return deckBadPixelFormat; }
int CGLDestroyRendererInfo(void *info) { return deckBadRenderer; }
int CGLEnable(void *ctx, int cap) {
    if (!ctx || ctx != (__bridge void *)NSOpenGLContext.currentContext) return deckBadContext;
    return cap == deckEnableBacking ? 0 : deckBadEnumeration;
}
const char *CGLErrorString(int status) { return status ? "Desktop OpenGL operation unavailable" : "No error"; }
int CGLFlushDrawable(void *ctx) {
    NSOpenGLContext *current = NSOpenGLContext.currentContext;
    if (!current || ctx != (__bridge void *)current) return deckBadContext;
    return [current presentDrawable] ? 0 : deckBadDrawable;
}
void *CGLGetCurrentContext(void) { return (__bridge void *)NSOpenGLContext.currentContext; }
void *CGLGetPixelFormat(void *ctx) {
    NSOpenGLContext *current = NSOpenGLContext.currentContext;
    return current && ctx == (__bridge void *)current ? current.pixelFormat.CGLPixelFormatObj : NULL;
}
void CGLReleaseContext(void *ctx) {}
int CGLSetCurrentContext(void *ctx) {
    if (!ctx) [NSOpenGLContext clearCurrentContext];
    else [[NSOpenGLContext contextForCGLObject:ctx] makeCurrentContext];
    return ctx == CGLGetCurrentContext() ? 0 : deckBadContext;
}
int CGLGetParameter(void *ctx, int key, int *value) {
    NSOpenGLContext *current = NSOpenGLContext.currentContext;
    if (!current || ctx != (__bridge void *)current) return deckBadContext;
    if (!value) return deckBadValue;
    if (key != deckBackingSize && key != deckSwapInterval) return deckBadEnumeration;
    [current getValues:value forParameter:key];
    return 0;
}
int CGLSetParameter(void *ctx, int key, const int *value) {
    NSOpenGLContext *current = NSOpenGLContext.currentContext;
    if (!current || ctx != (__bridge void *)current) return deckBadContext;
    if (!value) return deckBadValue;
    if (key == deckBackingSize) {
        if (value[0] <= 0 || value[1] <= 0) return deckBadValue;
        // The window drives the drawable size. Acknowledge the guest's
        // resize only once the actual renderbuffer has those dimensions.
        [current update];
        GLint actual[2];
        [current getValues:actual forParameter:key];
        return value[0] == actual[0] && value[1] == actual[1] ? 0 : deckBadDrawable;
    }
    if (key != deckSwapInterval) return deckBadEnumeration;
    [current setValues:value forParameter:key];
    return 0;
}
void *DeckContextGLImport(const char *name) {
    static const struct { const char *name; void *function; } entries[] = {
        {"CGLGetCurrentContext", CGLGetCurrentContext}, {"CGLSetCurrentContext", CGLSetCurrentContext},
        {"CGLGetPixelFormat", CGLGetPixelFormat}, {"CGLFlushDrawable", CGLFlushDrawable},
        {"CGLGetParameter", CGLGetParameter}, {"CGLSetParameter", CGLSetParameter},
        {"CGLEnable", CGLEnable}, {"CGLErrorString", CGLErrorString}
    };
    for (size_t i = 0; i < sizeof(entries) / sizeof(*entries); i++)
        if (!strcmp(name, entries[i].name)) return entries[i].function;
    return NULL;
}
CVReturn CVOpenGLTextureCacheCreate(CFAllocatorRef allocator, CFDictionaryRef attrs,
                                    void *ctx, void *fmt, CFDictionaryRef tex, void **out) {
    if (out) *out = NULL;
    return kCVReturnInvalidArgument;
}
CVReturn CVOpenGLTextureCacheCreateTextureFromImage(CFAllocatorRef allocator, void *cache,
                                                    void *image, CFDictionaryRef attrs, void **out) {
    if (out) *out = NULL;
    return kCVReturnInvalidArgument;
}
void CVOpenGLTextureCacheFlush(void *cache, uint64_t flags) {}
void CVOpenGLTextureCacheRelease(void *cache) {}
uint32_t CVOpenGLTextureGetName(void *texture) { return 0; }
uint32_t CVOpenGLTextureGetTarget(void *texture) { return 0; }
