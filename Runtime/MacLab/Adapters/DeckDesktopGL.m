// SPDX-License-Identifier: GPL-3.0-only
// The desktop CGL and legacy video-texture APIs remain unavailable.
// DeckRunnerGL implements a limited NSOpenGLContext path separately.
#import <CoreVideo/CVReturn.h>
#import <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#import "AppKit.h"
#include "DeckRunnerGL.inc"

enum { deckBadPixelFormat = 10002, deckBadContext = 10004, deckBadRenderer = 10003 };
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
int CGLEnable(void *ctx, int cap) { return deckBadContext; }
const char *CGLErrorString(int status) { return "Desktop OpenGL unavailable"; }
int CGLFlushDrawable(void *ctx) { return deckBadContext; }
void *CGLGetCurrentContext(void) { return NULL; }
void *CGLGetPixelFormat(void *ctx) { return NULL; }
void CGLReleaseContext(void *ctx) {}
int CGLSetCurrentContext(void *ctx) { return deckBadContext; }
int CGLSetParameter(void *ctx, int key, const int *value) { return deckBadContext; }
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
