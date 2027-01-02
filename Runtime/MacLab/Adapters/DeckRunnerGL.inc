// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// A desktop GameMaker runner combines an immediate-mode splash with a
// shader renderer. Keep both on one ES context and one window drawable.
#import "DeckLaunchEvent.h"
#import <OpenGLES/ES3/gl.h>
#import <OpenGLES/EAGLDrawable.h>
#import <QuartzCore/CAEAGLLayer.h>
#include <stdatomic.h>
#include <stdlib.h>

#include "DeckGLFormat.h"
static BOOL runnerGL;
static atomic_bool windowGL;
static atomic_bool legacyGL;
BOOL DeckUsesRunnerGL(void) { return runnerGL; }
BOOL DeckUsedWindowGL(void) { return atomic_load(&windowGL); }
void DeckSetLegacyGL(BOOL enabled) { atomic_store(&legacyGL, enabled); }
BOOL DeckLegacyGLEnabled(void) { return atomic_load(&legacyGL); }
__attribute__((constructor)) static void deckInitLegacyGL(void) {
    const char *env = getenv("GLADIOS_MAC_LEGACY_GL");
    if (env && !strcmp(env, "1")) atomic_store(&legacyGL, true);
}

@interface NSOpenGLPixelFormat : NSObject
@property(nonatomic, readonly) uint32_t profile;
@end
@implementation NSOpenGLPixelFormat
- (instancetype)initWithAttributes:(const uint32_t *)attrs {
    uint32_t profile = runnerGL ? DeckGLLegacy : DeckGLWindowProfile(attrs, 64);
    if (!profile && atomic_load(&legacyGL)) profile = DeckGLCompatProfile(attrs, 64);
    if (!profile) {
        DeckObserveService(DeckServiceOpenGL, 1);
        return nil;
    }
    if ((self = [super init])) _profile = profile;
    return self;
}
- (GLint)numberOfVirtualScreens { return 1; }
- (void *)CGLPixelFormatObj { return (__bridge void *)self; }
- (void)getValues:(GLint *)values forAttribute:(uint32_t)attribute forVirtualScreen:(GLint)screen {
    if (values) *values = screen == 0 ? (GLint)DeckGLWindowValue(_profile, attribute) : 0;
}
@end

typedef struct { GLfloat x, y, u, v, r, g, b, a; } DeckVertex;
typedef struct { GLfloat x, y, tx, ty; } DeckTransform;
typedef struct {
    DeckTransform stack[16];
    unsigned top;
} DeckMatrix;
typedef struct {
    DeckMatrix model, projection;
    GLenum mode, primitive;
    BOOL textured;
    GLfloat u, v;
    GLfloat r, g, b, a;
    unsigned count;
    DeckVertex vertices[256];
    GLuint program, vao, buffer;
} DeckImmediate;
static const DeckTransform identity = {1, 1, 0, 0};

@interface NSOpenGLContext : NSObject {
@public
    GLuint window;
    DeckImmediate immediate;
}
@property(nonatomic, weak) NSView *view;
@property(nonatomic, strong) NSOpenGLPixelFormat *pixelFormat;
+ (instancetype)currentContext;
+ (instancetype)contextForCGLObject:(void *)object;
- (void)makeCurrentContext;
- (void)update;
@end
static NSString *const currentKey = @"DeckRunnerGL.current";
// Never send an Objective-C message to an arbitrary guest CGL pointer.
// A window or guest retains the context, not this lookup table.
static NSMapTable<NSValue *, NSOpenGLContext *> *windowContexts(void) {
    static NSMapTable *contexts;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ contexts = [NSMapTable strongToWeakObjectsMapTable]; });
    return contexts;
}
enum { deckSwapInterval = 222, deckBackingSize = 304, deckEnableBacking = 305,
       deckProjection = 0x1701, deckQuads = 7 };
@implementation NSOpenGLContext {
    EAGLContext *_es;
    CAEAGLLayer *_drawable;
    GLuint _color, _depth;
    CGSize _size;
    GLint _pixels[2];
    GLint _swapInterval;
}
+ (instancetype)currentContext {
    NSOpenGLContext *context = NSThread.currentThread.threadDictionary[currentKey];
    return context && [EAGLContext currentContext] == context->_es ? context : nil;
}
+ (instancetype)contextForCGLObject:(void *)object {
    NSMapTable *contexts = windowContexts();
    @synchronized (contexts) { return [contexts objectForKey:[NSValue valueWithPointer:object]]; }
}
+ (void)clearCurrentContext {
    if (![self currentContext]) return;
    [EAGLContext setCurrentContext:nil];
    [NSThread.currentThread.threadDictionary removeObjectForKey:currentKey];
}
- (instancetype)initWithFormat:(NSOpenGLPixelFormat *)fmt shareContext:(NSOpenGLContext *)share {
    if (!fmt) {
        DeckObserveService(DeckServiceOpenGL, 1);
        return nil;
    }
    if ((self = [super init])) {
        _es = share ? [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3 sharegroup:share->_es.sharegroup]
                    : [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];
        if (!_es) return nil;
        _pixelFormat = fmt;
        NSMapTable *contexts = windowContexts();
        @synchronized (contexts) {
            [contexts setObject:self forKey:[NSValue valueWithPointer:(__bridge void *)self]];
        }
        immediate.model.stack[0] = immediate.projection.stack[0] = identity;
        immediate.r = immediate.g = immediate.b = immediate.a = 1.0f;
    }
    return self;
}
- (void *)CGLContextObj { return (__bridge void *)self; }
- (GLint)currentVirtualScreen { return 0; }
- (void)setView:(NSView *)view {
    if (view != _view) {
        [_drawable removeFromSuperlayer];
        _view = view;
        _size = CGSizeZero;
        _drawable = nil;
        if (view) {
            view.wantsLayer = YES;
            _drawable = [CAEAGLLayer layer];
            _drawable.opaque = YES;
            _drawable.contentsScale = 1;
            _drawable.drawableProperties = @{ kEAGLDrawablePropertyRetainedBacking: @NO,
                                              kEAGLDrawablePropertyColorFormat: kEAGLColorFormatRGBA8 };
            [view.layer addSublayer:_drawable];
        }
    }
    [self update];
}
- (void)clearDrawable { self.view = nil; }
- (void)makeCurrentContext {
    if (![EAGLContext setCurrentContext:_es]) return;
    NSThread.currentThread.threadDictionary[currentKey] = self;
    if (!window || !CGSizeEqualToSize(_size, _drawable.bounds.size)) [self update];
}
- (void)update {
    NSView *view = _view;
    if (!view || !_drawable || CGRectIsEmpty(view.bounds)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _drawable.frame = view.layer.bounds;
    [CATransaction commit];
    if ([EAGLContext currentContext] != _es || CGSizeEqualToSize(_size, _drawable.bounds.size)) return;
    GLint draw = 0, read = 0, color = 0;
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &draw);
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &read);
    glGetIntegerv(GL_RENDERBUFFER_BINDING, &color);
    if (!window) {
        glGenFramebuffers(1, &window);
        glGenRenderbuffers(1, &_color);
        glGenRenderbuffers(1, &_depth);
    }
    glBindFramebuffer(GL_FRAMEBUFFER, window);
    glBindRenderbuffer(GL_RENDERBUFFER, _color);
    BOOL initial = CGSizeEqualToSize(_size, CGSizeZero);
    _size = CGSizeZero;
    if ([_es renderbufferStorage:GL_RENDERBUFFER fromDrawable:_drawable]) {
        GLint width = 0, height = 0;
        glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_WIDTH, &width);
        glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_HEIGHT, &height);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, _color);
        glBindRenderbuffer(GL_RENDERBUFFER, _depth);
        glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, width, height);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, _depth);
        if (glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE) {
            if (initial) glViewport(0, 0, width, height);
            if (!runnerGL) atomic_store(&windowGL, true);
            _pixels[0] = width;
            _pixels[1] = height;
            _size = _drawable.bounds.size;
        }
    }
    glBindRenderbuffer(GL_RENDERBUFFER, color);
    if (draw) glBindFramebuffer(GL_DRAW_FRAMEBUFFER, draw);
    if (read) glBindFramebuffer(GL_READ_FRAMEBUFFER, read);
}
- (BOOL)presentDrawable {
    if ([EAGLContext currentContext] != _es || !_color || CGSizeEqualToSize(_size, CGSizeZero)) return NO;
    GLint previous = 0;
    glGetIntegerv(GL_RENDERBUFFER_BINDING, &previous);
    glBindRenderbuffer(GL_RENDERBUFFER, _color);
    BOOL presented = [_es presentRenderbuffer:GL_RENDERBUFFER];
    if (!presented) _size = CGSizeZero;
    glBindRenderbuffer(GL_RENDERBUFFER, previous);
    return presented;
}
- (void)flushBuffer { [self presentDrawable]; }
- (void)setValues:(const GLint *)values forParameter:(GLint)p {
    if (p == deckSwapInterval && values) _swapInterval = *values;
}
- (void)getValues:(GLint *)values forParameter:(GLint)p {
    if (!values) return;
    if (p == deckBackingSize) {
        BOOL ready = !CGSizeEqualToSize(_size, CGSizeZero);
        values[0] = ready ? _pixels[0] : 0;
        values[1] = ready ? _pixels[1] : 0;
    } else *values = p == deckSwapInterval ? _swapInterval : 0;
}
- (void)deckReleaseContext {
    if (NSThread.currentThread.threadDictionary[currentKey] == self) {
        [NSThread.currentThread.threadDictionary removeObjectForKey:currentKey];
    }
    if (_es) {
        [EAGLContext setCurrentContext:_es];
        if (window) { glDeleteFramebuffers(1, &window); window = 0; }
        if (_color) { glDeleteRenderbuffers(1, &_color); _color = 0; }
        if (_depth) { glDeleteRenderbuffers(1, &_depth); _depth = 0; }
        if (immediate.program) { glDeleteProgram(immediate.program); immediate.program = 0; }
        if (immediate.vao) { glDeleteVertexArrays(1, &immediate.vao); immediate.vao = 0; }
        if (immediate.buffer) { glDeleteBuffers(1, &immediate.buffer); immediate.buffer = 0; }
        [_drawable removeFromSuperlayer];
        _drawable = nil;
        _view = nil;
        _size = CGSizeZero;
        _pixels[0] = _pixels[1] = 0;
        [EAGLContext setCurrentContext:nil];
        _es = nil;
    } else {
        [_drawable removeFromSuperlayer];
        _drawable = nil;
        _view = nil;
        _size = CGSizeZero;
    }
}
@end

__attribute__((visibility("default")))
void DeckResetRunnerGL(void) {
    NSMapTable *contexts = windowContexts();
    NSArray<NSOpenGLContext *> *snapshot;
    @synchronized (contexts) {
        snapshot = contexts.objectEnumerator.allObjects;
        [contexts removeAllObjects];
    }
    for (NSOpenGLContext *context in snapshot) {
        [context deckReleaseContext];
    }
    [NSOpenGLContext clearCurrentContext];
}

static void bindFramebuffer(GLenum target, GLuint framebuffer) {
    NSOpenGLContext *context = NSOpenGLContext.currentContext;
    glBindFramebuffer(target, framebuffer || !context ? framebuffer : context->window);
}
static bool windowBound(GLenum target) {
    NSOpenGLContext *context = NSOpenGLContext.currentContext;
    if (!context || !context->window) return false;
    GLint framebuffer;
    glGetIntegerv(target, &framebuffer);
    return (GLuint)framebuffer == context->window;
}
static void getInteger(GLenum key, GLint *value) {
    const GLenum drawBuffer = 0x0C01; // GL_DRAW_BUFFER
    glGetIntegerv(key == drawBuffer ? GL_DRAW_BUFFER0 : key, value);
    if (key == GL_FRAMEBUFFER_BINDING || key == GL_READ_FRAMEBUFFER_BINDING) {
        NSOpenGLContext *context = NSOpenGLContext.currentContext;
        if (context && (GLuint)*value == context->window) *value = 0;
    } else if (key == drawBuffer || key == GL_DRAW_BUFFER0 || key == GL_READ_BUFFER) {
        GLenum target = key == GL_READ_BUFFER ? GL_READ_FRAMEBUFFER_BINDING : GL_DRAW_FRAMEBUFFER_BINDING;
        if (*value == GL_COLOR_ATTACHMENT0 && windowBound(target)) *value = GL_BACK;
    }
}
static void texImage(GLenum target, GLint level, GLint internal, GLsizei width, GLsizei height,
                     GLint border, GLenum format, GLenum type, const void *pixels) {
    // Older glTexImage2D callers give a component count as the internal format.
    if (internal == 4) internal = GL_RGBA;
    else if (internal == 3) internal = GL_RGB;
    glTexImage2D(target, level, internal, width, height, border, format, type, pixels);
}
static void clearDepth(double value) { glClearDepthf(value); }
static void depthRange(double near, double far) { glDepthRangef(near, far); }
static GLenum windowBuffer(GLenum mode, GLenum target) {
    return (mode == GL_BACK || mode == GL_FRONT) && windowBound(target) ? GL_COLOR_ATTACHMENT0 : mode;
}
static void drawBuffer(GLenum mode) {
    mode = windowBuffer(mode, GL_DRAW_FRAMEBUFFER_BINDING);
    glDrawBuffers(1, &mode);
}
static void drawBuffers(GLsizei count, const GLenum *modes) {
    if (count == 1 && modes) drawBuffer(modes[0]);
    else glDrawBuffers(count, modes);
}
static void readBuffer(GLenum mode) {
    glReadBuffer(windowBuffer(mode, GL_READ_FRAMEBUFFER_BINDING));
}

static void desktopInteger(GLenum key, GLint *out);
static void desktopDeleteFramebuffers(GLsizei count, const GLuint *names);
static void desktopShader(GLuint shader, GLsizei count, const GLchar *const *strings, const GLint *lengths);

static void getDouble(GLenum key, double *out) {
    if (!out) return;
    const GLenum drawBufferEnum = 0x0C01; // GL_DRAW_BUFFER
    const GLenum profileMask = 0x9126; // GL_CONTEXT_PROFILE_MASK
    const GLenum modelviewMatrix = 0x0BA6; // GL_MODELVIEW_MATRIX
    const GLenum projectionMatrix = 0x0BA7; // GL_PROJECTION_MATRIX
    const GLenum smoothPointSizeRange = 0x0B12; // GL_SMOOTH_POINT_SIZE_RANGE
    const GLenum smoothLineWidthRange = 0x0B22; // GL_SMOOTH_LINE_WIDTH_RANGE
    if (key == drawBufferEnum || key == GL_DRAW_BUFFER0 || key == GL_READ_BUFFER ||
        key == GL_FRAMEBUFFER_BINDING || key == GL_READ_FRAMEBUFFER_BINDING ||
        key == GL_NUM_EXTENSIONS || key == GL_MAJOR_VERSION || key == GL_MINOR_VERSION ||
        key == profileMask) {
        GLint value = 0;
        desktopInteger(key, &value);
        *out = (double)value;
        return;
    }
    NSOpenGLContext *context = NSOpenGLContext.currentContext;
    if ((key == modelviewMatrix || key == projectionMatrix) && context && (runnerGL || atomic_load(&legacyGL))) {
        const DeckMatrix *m = key == projectionMatrix ? &context->immediate.projection : &context->immediate.model;
        DeckTransform a = m->stack[m->top];
        const double matrix[16] = {
            a.x, 0, 0, 0,
            0, a.y, 0, 0,
            0, 0, 1, 0,
            a.tx, a.ty, 0, 1
        };
        memcpy(out, matrix, sizeof(matrix));
        return;
    }
    if (key == smoothLineWidthRange) key = GL_ALIASED_LINE_WIDTH_RANGE;
    else if (key == smoothPointSizeRange) key = GL_ALIASED_POINT_SIZE_RANGE;

    GLenum countKey = 0;
    if (key == GL_COMPRESSED_TEXTURE_FORMATS) countKey = GL_NUM_COMPRESSED_TEXTURE_FORMATS;
    else if (key == GL_SHADER_BINARY_FORMATS) countKey = GL_NUM_SHADER_BINARY_FORMATS;
    else if (key == GL_PROGRAM_BINARY_FORMATS) countKey = GL_NUM_PROGRAM_BINARY_FORMATS;
    if (countKey) {
        GLint count = 0;
        glGetIntegerv(countKey, &count);
        if (count > 0 && count <= 4096) {
            GLint *tmp = calloc((size_t)count, sizeof *tmp);
            if (tmp) {
                glGetIntegerv(key, tmp);
                for (GLint i = 0; i < count; i++) out[i] = (double)tmp[i];
                free(tmp);
            }
        }
        return;
    }

    // Two distinct quiet-NaN sentinels determine exactly how many elements
    // glGetFloatv writes without overflowing callers' stack buffers.
    const uint32_t sentinelA = 0x7FC1A2B3u;
    const uint32_t sentinelB = 0x7FC2C3D4u;
    union { GLfloat f[16]; uint32_t u[16]; } a, b;
    for (int i = 0; i < 16; i++) a.u[i] = sentinelA;
    glGetFloatv(key, a.f);
    if (a.u[0] == sentinelA) return;
    for (int i = 0; i < 16; i++) b.u[i] = sentinelB;
    glGetFloatv(key, b.f);
    for (int i = 0; i < 16; i++) {
        if (a.u[i] == sentinelA && b.u[i] == sentinelB) break;
        out[i] = (double)a.f[i];
    }
}

// The runner supplies GLSL 1.20 using the attribute/varying syntax shared
// by GLSL ES 1.00. Preserve the caller's lengths and all subsequent lines.
static void shaderSource(GLuint shader, GLsizei count, const GLchar *const *strings, const GLint *lengths) {
    static const char version[] = "#version 120";
    static const char header[] = "#version 100\nprecision highp float; precision highp int;\n";
    if (count > 0 && count < 1024 && strings && strings[0]) {
        size_t first = lengths && lengths[0] >= 0 ? (size_t)lengths[0] : strlen(strings[0]);
        if (first >= sizeof(version) && !memcmp(strings[0], version, sizeof(version) - 1) &&
            strchr(" \t\r\n", strings[0][sizeof(version) - 1])) {
            const char *newline = memchr(strings[0], '\n', first);
            if (newline && first <= INT_MAX) {
                size_t offset = newline + 1 - strings[0];
                const GLchar *parts[count + 1];
                GLint sizes[count + 1];
                parts[0] = header;
                sizes[0] = sizeof(header) - 1;
                parts[1] = strings[0] + offset;
                sizes[1] = (GLint)(first - offset);
                for (GLsizei i = 1; i < count; i++) {
                    parts[i + 1] = strings[i];
                    sizes[i + 1] = lengths ? lengths[i] : -1;
                }
                glShaderSource(shader, count + 1, parts, sizes);
                return;
            }
        }
    }
    desktopShader(shader, count, strings, lengths);
}

// The only fixed-function geometry here is textured or vertex-colored 2D.
// Keep the two matrix stacks independent and leave the game's shader state intact.
static DeckImmediate *state(void) {
    NSOpenGLContext *context = NSOpenGLContext.currentContext;
    return context ? &context->immediate : NULL;
}
static void enable(GLenum cap) {
    if (cap != GL_TEXTURE_2D) return glEnable(cap);
    DeckImmediate *s = state();
    if (s) s->textured = YES;
}
static void disable(GLenum cap) {
    if (cap != GL_TEXTURE_2D) return glDisable(cap);
    DeckImmediate *s = state();
    if (s) s->textured = NO;
}
static DeckMatrix *matrix(void) {
    DeckImmediate *s = state();
    return s ? (s->mode == deckProjection ? &s->projection : &s->model) : NULL;
}
static void matrixMode(GLenum mode) { DeckImmediate *s = state(); if (s) s->mode = mode; }
static void loadIdentity(void) { DeckMatrix *m = matrix(); if (m) m->stack[m->top] = identity; }
static void pushMatrix(void) {
    DeckMatrix *m = matrix();
    if (!m || m->top + 1 >= sizeof(m->stack) / sizeof(*m->stack)) return;
    m->stack[m->top + 1] = m->stack[m->top];
    m->top++;
}
static void popMatrix(void) { DeckMatrix *m = matrix(); if (m && m->top) m->top--; }
static void ortho(double l, double r, double b, double t) {
    DeckMatrix *m = matrix();
    if (!m || l == r || b == t) return;
    DeckTransform *a = &m->stack[m->top];
    a->tx -= a->x * (r + l) / (r - l);
    a->ty -= a->y * (t + b) / (t - b);
    a->x *= 2 / (r - l);
    a->y *= 2 / (t - b);
}
static void ortho6(double l, double r, double b, double t, double n, double f) {
    (void)n;
    (void)f;
    ortho(l, r, b, t);
}
static void translatef(GLfloat x, GLfloat y, GLfloat z) {
    (void)z;
    DeckMatrix *m = matrix();
    if (!m) return;
    DeckTransform *a = &m->stack[m->top];
    a->tx += a->x * x;
    a->ty += a->y * y;
}
static void translated(double x, double y, double z) {
    translatef((GLfloat)x, (GLfloat)y, (GLfloat)z);
}
static void scalef(GLfloat x, GLfloat y, GLfloat z) {
    (void)z;
    DeckMatrix *m = matrix();
    if (!m) return;
    DeckTransform *a = &m->stack[m->top];
    a->x *= x;
    a->y *= y;
}
static void scaled(double x, double y, double z) {
    scalef((GLfloat)x, (GLfloat)y, (GLfloat)z);
}
static void begin(GLenum primitive) {
    DeckImmediate *s = state();
    if (s) { s->count = 0; s->primitive = primitive; }
}
static void texCoord(GLfloat u, GLfloat v) {
    DeckImmediate *s = state();
    if (s) { s->u = u; s->v = v; }
}
static void texCoord2d(double u, double v) { texCoord((GLfloat)u, (GLfloat)v); }
static void texCoord2i(GLint u, GLint v) { texCoord((GLfloat)u, (GLfloat)v); }
static void color4f(GLfloat r, GLfloat g, GLfloat b, GLfloat a) {
    DeckImmediate *s = state();
    if (s) { s->r = r; s->g = g; s->b = b; s->a = a; }
}
static void color3f(GLfloat r, GLfloat g, GLfloat b) { color4f(r, g, b, 1.0f); }
static void color4ub(GLubyte r, GLubyte g, GLubyte b, GLubyte a) {
    color4f(r / 255.0f, g / 255.0f, b / 255.0f, a / 255.0f);
}
static void color3ub(GLubyte r, GLubyte g, GLubyte b) { color4ub(r, g, b, 255); }
static void vertex(GLfloat x, GLfloat y) {
    DeckImmediate *s = state();
    if (!s || s->count >= sizeof(s->vertices) / sizeof(*s->vertices)) return;
    DeckTransform a = s->model.stack[s->model.top], p = s->projection.stack[s->projection.top];
    s->vertices[s->count++] = (DeckVertex){ (x * a.x + a.tx) * p.x + p.tx,
                                           (y * a.y + a.ty) * p.y + p.ty,
                                           s->u, s->v, s->r, s->g, s->b, s->a };
}
static void vertex2i(GLint x, GLint y) { vertex((GLfloat)x, (GLfloat)y); }
static void vertex2d(double x, double y) { vertex((GLfloat)x, (GLfloat)y); }
static void vertex3f(GLfloat x, GLfloat y, GLfloat z) { (void)z; vertex(x, y); }
static void vertex3d(double x, double y, double z) { (void)z; vertex((GLfloat)x, (GLfloat)y); }
static void attach(GLuint program, GLenum type, const char *source) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, NULL);
    glCompileShader(shader);
    glAttachShader(program, shader);
    glDeleteShader(shader);
}
static BOOL createSplash(DeckImmediate *s) {
    GLuint program = glCreateProgram();
    attach(program, GL_VERTEX_SHADER, "#version 300 es\n"
           "layout(location=0) in vec4 xyuv; layout(location=1) in vec4 rgba;"
           "out vec2 uv; out vec4 vColor;"
           "void main(){gl_Position=vec4(xyuv.xy,0.,1.);uv=xyuv.zw;vColor=rgba;}");
    attach(program, GL_FRAGMENT_SHADER, "#version 300 es\n"
           "precision mediump float; in vec2 uv; in vec4 vColor;"
           "uniform sampler2D image; out vec4 color;"
           "uniform bool textured; void main(){color=(textured?texture(image,uv):vec4(1.))*vColor;}");
    glLinkProgram(program);
    GLint linked = 0;
    glGetProgramiv(program, GL_LINK_STATUS, &linked);
    if (!linked) { glDeleteProgram(program); return NO; }
    s->program = program;
    glGenVertexArrays(1, &s->vao);
    glGenBuffers(1, &s->buffer);
    glBindVertexArray(s->vao);
    glBindBuffer(GL_ARRAY_BUFFER, s->buffer);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 4, GL_FLOAT, GL_FALSE, sizeof(DeckVertex), NULL);
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, sizeof(DeckVertex), (const void *)(4 * sizeof(GLfloat)));
    return YES;
}
static void end(void) {
    DeckImmediate *s = state();
    if (!s || !s->count) return;
    GLint program, vao, buffer;
    glGetIntegerv(GL_CURRENT_PROGRAM, &program);
    glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &vao);
    glGetIntegerv(GL_ARRAY_BUFFER_BINDING, &buffer);
    if (!s->program && !createSplash(s)) return;
    glUseProgram(s->program);
    glUniform1i(glGetUniformLocation(s->program, "textured"), s->textured);
    glBindVertexArray(s->vao);
    glBindBuffer(GL_ARRAY_BUFFER, s->buffer);
    glBufferData(GL_ARRAY_BUFFER, s->count * sizeof(DeckVertex), s->vertices, GL_STREAM_DRAW);
    if (s->primitive == deckQuads) {
        for (unsigned i = 0; i + 4 <= s->count; i += 4) glDrawArrays(GL_TRIANGLE_FAN, i, 4);
    } else {
        glDrawArrays(s->primitive, 0, s->count);
    }
    glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, buffer);
    glUseProgram(program);
}

static void *sharedGLImport(const char *name) {
    static const struct { const char *name; void *function; } bindings[] = {
        {"glBindFramebuffer", bindFramebuffer}, {"glBindFramebufferEXT", bindFramebuffer},
        {"glBindRenderbufferEXT", glBindRenderbuffer}, {"glCheckFramebufferStatusEXT", glCheckFramebufferStatus},
        {"glDeleteFramebuffersEXT", desktopDeleteFramebuffers}, {"glDeleteRenderbuffersEXT", glDeleteRenderbuffers},
        {"glFramebufferRenderbufferEXT", glFramebufferRenderbuffer},
        {"glFramebufferTexture2DEXT", glFramebufferTexture2D},
        {"glGenFramebuffersEXT", glGenFramebuffers}, {"glGenRenderbuffersEXT", glGenRenderbuffers},
        {"glRenderbufferStorageEXT", glRenderbufferStorage},
        {"glGenerateMipmapEXT", glGenerateMipmap}, {"glBlitFramebufferEXT", glBlitFramebuffer},
        {"glRenderbufferStorageMultisampleEXT", glRenderbufferStorageMultisample},
        {"glFramebufferTextureLayerEXT", glFramebufferTextureLayer},
        {"glBindFramebufferARB", bindFramebuffer}, {"glBindRenderbufferARB", glBindRenderbuffer},
        {"glCheckFramebufferStatusARB", glCheckFramebufferStatus},
        {"glDeleteFramebuffersARB", desktopDeleteFramebuffers}, {"glDeleteRenderbuffersARB", glDeleteRenderbuffers},
        {"glFramebufferRenderbufferARB", glFramebufferRenderbuffer},
        {"glFramebufferTexture2DARB", glFramebufferTexture2D},
        {"glGenFramebuffersARB", glGenFramebuffers}, {"glGenRenderbuffersARB", glGenRenderbuffers},
        {"glRenderbufferStorageARB", glRenderbufferStorage},
        {"glGenerateMipmapARB", glGenerateMipmap}, {"glBlitFramebufferARB", glBlitFramebuffer},
        {"glRenderbufferStorageMultisampleARB", glRenderbufferStorageMultisample},
        {"glBindVertexArrayAPPLE", glBindVertexArray}, {"glDeleteVertexArraysAPPLE", glDeleteVertexArrays},
        {"glGenVertexArraysAPPLE", glGenVertexArrays}, {"glIsVertexArrayAPPLE", glIsVertexArray},
        {"glActiveTextureARB", glActiveTexture}, {"glBindBufferARB", glBindBuffer},
        {"glBufferDataARB", glBufferData}, {"glBufferSubDataARB", glBufferSubData},
        {"glDeleteBuffersARB", glDeleteBuffers}, {"glGenBuffersARB", glGenBuffers},
        {"glIsBufferARB", glIsBuffer}, {"glGetBufferParameterivARB", glGetBufferParameteriv},
        {"glUnmapBufferARB", glUnmapBuffer}, {"glDrawBuffersARB", drawBuffers},
        {"glBlendEquationEXT", glBlendEquation}, {"glBlendEquationSeparateEXT", glBlendEquationSeparate},
        {"glBlendFuncSeparateEXT", glBlendFuncSeparate},
        {"glDrawArraysInstancedARB", glDrawArraysInstanced}, {"glDrawArraysInstancedEXT", glDrawArraysInstanced},
        {"glDrawElementsInstancedARB", glDrawElementsInstanced}, {"glDrawElementsInstancedEXT", glDrawElementsInstanced},
        {"glVertexAttribDivisorARB", glVertexAttribDivisor},
        {"glGetIntegerv", getInteger}, {"glGetDoublev", getDouble},
        {"glDrawBuffers", drawBuffers}, {"glReadBuffer", readBuffer},
        {"glClearDepth", clearDepth}, {"glDepthRange", depthRange}, {"glDrawBuffer", drawBuffer},
    };
    for (size_t i = 0; i < sizeof(bindings) / sizeof(*bindings); i++)
        if (!strcmp(name, bindings[i].name)) return bindings[i].function;
    return NULL;
}

static void *immediateGLImport(const char *name) {
    static const struct { const char *name; void *function; } bindings[] = {
        {"glEnable", enable}, {"glDisable", disable},
        {"glMatrixMode", matrixMode}, {"glLoadIdentity", loadIdentity},
        {"glPushMatrix", pushMatrix}, {"glPopMatrix", popMatrix},
        {"glOrtho", ortho6}, {"gluOrtho2D", ortho},
        {"glTranslatef", translatef}, {"glTranslated", translated},
        {"glScalef", scalef}, {"glScaled", scaled},
        {"glBegin", begin},
        {"glTexCoord2f", texCoord}, {"glTexCoord2d", texCoord2d}, {"glTexCoord2i", texCoord2i},
        {"glVertex2f", vertex}, {"glVertex2i", vertex2i}, {"glVertex2d", vertex2d},
        {"glVertex3f", vertex3f}, {"glVertex3d", vertex3d},
        {"glColor4f", color4f}, {"glColor3f", color3f},
        {"glColor4ub", color4ub}, {"glColor3ub", color3ub},
        {"glEnd", end}
    };
    for (size_t i = 0; i < sizeof(bindings) / sizeof(*bindings); i++)
        if (!strcmp(name, bindings[i].name)) return bindings[i].function;
    return NULL;
}

void *DeckLegacyGLImport(const char *name) {
    return immediateGLImport(name);
}

void *DeckRunnerGLImport(const char *name) {
    runnerGL = YES;
    if (!strcmp(name, "glShaderSource")) return shaderSource;
    if (!strcmp(name, "glTexImage2D")) return texImage;
    void *immediateEntry = immediateGLImport(name);
    if (immediateEntry) return immediateEntry;
    return sharedGLImport(name);
}

#include "DeckGLFunctions.inc"
