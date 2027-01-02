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

#include "DeckGLFormat.h"
static BOOL runnerGL;
static atomic_bool windowGL;
BOOL DeckUsesRunnerGL(void) { return runnerGL; }
BOOL DeckUsedWindowGL(void) { return atomic_load(&windowGL); }

@interface NSOpenGLPixelFormat : NSObject
@property(nonatomic, readonly) uint32_t profile;
@end
@implementation NSOpenGLPixelFormat
- (instancetype)initWithAttributes:(const uint32_t *)attrs {
    uint32_t profile = runnerGL ? DeckGLLegacy : DeckGLWindowProfile(attrs, 64);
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

typedef struct { GLfloat x, y, u, v; } DeckVertex;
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
@end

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
    glShaderSource(shader, count, strings, lengths);
}

// The only fixed-function geometry here is textured 2D. Keep the two
// matrix stacks independent and leave the game's shader state intact.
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
static void begin(GLenum primitive) {
    DeckImmediate *s = state();
    if (s) { s->count = 0; s->primitive = primitive; }
}
static void texCoord(GLfloat u, GLfloat v) {
    DeckImmediate *s = state();
    if (s) { s->u = u; s->v = v; }
}
static void vertex(GLfloat x, GLfloat y) {
    DeckImmediate *s = state();
    if (!s || s->count >= sizeof(s->vertices) / sizeof(*s->vertices)) return;
    DeckTransform a = s->model.stack[s->model.top], p = s->projection.stack[s->projection.top];
    s->vertices[s->count++] = (DeckVertex){ (x * a.x + a.tx) * p.x + p.tx,
                                           (y * a.y + a.ty) * p.y + p.ty, s->u, s->v };
}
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
           "layout(location=0) in vec4 xyuv; out vec2 uv;"
           "void main(){gl_Position=vec4(xyuv.xy,0.,1.);uv=xyuv.zw;}");
    attach(program, GL_FRAGMENT_SHADER, "#version 300 es\n"
           "precision mediump float; in vec2 uv; uniform sampler2D image; out vec4 color;"
           "uniform bool textured; void main(){color=textured?texture(image,uv):vec4(1.);}");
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
        {"glDeleteFramebuffersEXT", glDeleteFramebuffers}, {"glDeleteRenderbuffersEXT", glDeleteRenderbuffers},
        {"glFramebufferRenderbufferEXT", glFramebufferRenderbuffer},
        {"glFramebufferTexture2DEXT", glFramebufferTexture2D},
        {"glGenFramebuffersEXT", glGenFramebuffers}, {"glGenRenderbuffersEXT", glGenRenderbuffers},
        {"glRenderbufferStorageEXT", glRenderbufferStorage}, {"glGetIntegerv", getInteger},
        {"glDrawBuffers", drawBuffers}, {"glReadBuffer", readBuffer},
        {"glClearDepth", clearDepth}, {"glDepthRange", depthRange}, {"glDrawBuffer", drawBuffer},
    };
    for (size_t i = 0; i < sizeof(bindings) / sizeof(*bindings); i++)
        if (!strcmp(name, bindings[i].name)) return bindings[i].function;
    return NULL;
}

void *DeckRunnerGLImport(const char *name) {
    runnerGL = YES;
    static const struct { const char *name; void *function; } bindings[] = {
        {"glShaderSource", shaderSource},
        {"glTexImage2D", texImage}, {"glEnable", enable}, {"glDisable", disable},
        {"glMatrixMode", matrixMode}, {"glLoadIdentity", loadIdentity},
        {"glPushMatrix", pushMatrix}, {"glPopMatrix", popMatrix}, {"gluOrtho2D", ortho},
        {"glBegin", begin}, {"glTexCoord2f", texCoord}, {"glVertex2f", vertex}, {"glEnd", end}
    };
    for (size_t i = 0; i < sizeof(bindings) / sizeof(*bindings); i++)
        if (!strcmp(name, bindings[i].name)) return bindings[i].function;
    return sharedGLImport(name);
}

#include "DeckGLFunctions.inc"
