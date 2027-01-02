// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <UIKit/UIKit.h>
#include <assert.h>

// Supply the view contract without starting UIApplication. Use the actual
// context, import table, shader translation and 2D rendering implementation.
@interface NSView : UIView
@property BOOL wantsLayer;
@end
@implementation NSView @end
#include "DeckDesktopGL.m"
#include "DeckRunnerBinding.h"

static GLuint compileDesktop(GLenum type, const char *version, const char *flag, const char *body) {
    const char *parts[] = {version, flag, body};
    GLint lengths[] = {(GLint)strlen(version), -1, (GLint)strlen(body) - 1};
    GLuint shader = glCreateShader(type);
    desktopShader(shader, 3, parts, lengths);
    glCompileShader(shader);
    GLint ok = 0;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char message[512] = {0};
        glGetShaderInfoLog(shader, sizeof(message), NULL, message);
        fprintf(stderr, "%s\n", message);
    }
    assert(ok && parts[2] == body && lengths[1] == -1);
    return shader;
}

// Exercise desktop shader dispatch on a real ES implementation, without
// either Godot or the runner's fixed-function initialization.
static void testWindow(void) {
    assert(!DeckUsesRunnerGL() && !DeckWindowGLImport("glBegin") && !DeckWindowGLImport("glEnable"));
    const char *systemGL = "/System/Library/Frameworks/OpenGL.framework/OpenGL";
    assert(DeckSystemGLPath(systemGL) && !DeckRunnerGLBinding(systemGL, "glBegin", NSBundle.mainBundle));
    CFBundleRef framework = DeckGraphicsBundle(CFSTR("com.apple.opengl"));
    assert(framework && DeckGraphicsFunction(framework, CFSTR("glShaderSource")) == desktopShader);
    assert(DeckGraphicsFunction(framework, CFSTR("CGLGetCurrentContext")) == CGLGetCurrentContext);
    assert(DeckWindowBinding("glBindFramebuffer") == bindFramebuffer && DeckWindowBinding("glCreateShader"));
    assert(!DeckWindowBinding("CGLCreateContext") && !DeckWindowBinding("malloc"));
    assert(DeckWindowGLImport("glBindFramebufferEXT") == bindFramebuffer);
    assert(DeckWindowGLImport("glReadBuffer") == readBuffer && DeckWindowGLImport("glDrawBuffers") == drawBuffers);
    assert(DeckWindowGLImport("glShaderSource") == desktopShader);
    const uint32_t attributes[] = {5, 74, 99, 0x3200, 8, 24, 11, 8, 12, 24, 13, 8, 0};
    NSOpenGLPixelFormat *fmt = [[NSOpenGLPixelFormat alloc] initWithAttributes:attributes];
    NSOpenGLView *view = [[NSOpenGLView alloc] initWithFrame:CGRectZero pixelFormat:fmt];
    NSOpenGLContext *attached = view.openGLContext;
    assert(attached && attached.view == view && view.pixelFormat == fmt);
    [view clearGLContext];
    assert(!view.openGLContext && !attached.view);
    NSOpenGLContext *context = [[NSOpenGLContext alloc] initWithFormat:fmt shareContext:nil];
    [context makeCurrentContext];
    assert(context && !strncmp((const char *)desktopString(GL_VERSION), "3.3", 3));
    GLint value = -1;
    [fmt getValues:&value forAttribute:12 forVirtualScreen:0];
    assert(value == 24 && fmt.numberOfVirtualScreens == 1);
    assert(DeckContextGLImport("CGLGetParameter") == CGLGetParameter && !DeckContextGLImport("CGLUnknown"));
    void *cgl = CGLGetCurrentContext();
    assert(cgl == context.CGLContextObj && CGLGetPixelFormat(cgl) == fmt.CGLPixelFormatObj);
    GLint size[] = {1, 1}, interval = 1;
    assert(!CGLGetParameter(cgl, 304, size) && !size[0] && !size[1]);
    assert(CGLFlushDrawable(cgl) == deckBadDrawable);
    assert(CGLSetParameter(cgl, 304, size) == deckBadValue);
    assert(!CGLSetParameter(cgl, 222, &interval));
    assert(!CGLGetParameter(cgl, 222, &value) && value == 1);
    assert(CGLSetCurrentContext(&interval) == deckBadContext && CGLGetCurrentContext() == cgl);
    assert(!CGLSetCurrentContext(NULL) && !CGLGetCurrentContext());
    assert(!CGLSetCurrentContext(cgl) && CGLGetCurrentContext() == cgl);
    desktopInteger(GL_NUM_EXTENSIONS, &value);
    assert(value == 1 && desktopStringi(GL_EXTENSIONS, 0) && !desktopStringi(GL_EXTENSIONS, 1));
    desktopInteger(0x9126, &value);
    assert(value == 1);
    GLuint color, target, texture;
    GLuint buffer;
    glGenBuffers(1, &buffer);
    glBindBuffer(GL_ARRAY_BUFFER, buffer);
    glBufferData(GL_ARRAY_BUFFER, 64, NULL, GL_DYNAMIC_DRAW);
    void *(*map)(GLenum, GLenum) = DeckGraphicsFunction(framework, CFSTR("glMapBuffer"));
    assert(map && map(GL_ARRAY_BUFFER, 0x88B9));
    assert(glUnmapBuffer(GL_ARRAY_BUFFER));
    glDeleteBuffers(1, &buffer);
    glGenFramebuffers(1, &context->window);
    glGenRenderbuffers(1, &color);
    glBindRenderbuffer(GL_RENDERBUFFER, color);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 8, 8);
    bindFramebuffer(GL_FRAMEBUFFER, 0);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, color);
    assert(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    const GLenum back = GL_BACK;
    drawBuffers(1, &back);
    readBuffer(GL_BACK);
    desktopInteger(GL_DRAW_BUFFER0, &value);
    assert(value == GL_BACK);
    desktopInteger(GL_READ_BUFFER, &value);
    assert(value == GL_BACK);
    const char *flag = "#define GLES_OVER_GL\n";
    GLuint vertexShader = compileDesktop(GL_VERTEX_SHADER, "#version 150\n", flag,
        "void main() { vec2 p=vec2(gl_VertexID==1?3.:-1., gl_VertexID==2?3.:-1.); gl_Position=vec4(p,0.,1.); }!");
    GLuint fragment = compileDesktop(GL_FRAGMENT_SHADER, "#version 330 core\r\n", flag,
        "#ifdef GLES_OVER_GL\n#error should select ES\n#endif\nout vec4 c; void main(){ c=vec4(0.,1.,0.,1.); }!");
    GLuint program = glCreateProgram();
    glAttachShader(program, vertexShader);
    glAttachShader(program, fragment);
    glLinkProgram(program);
    glGetProgramiv(program, GL_LINK_STATUS, &value);
    assert(value);
    glUseProgram(program);
    glViewport(0, 0, 8, 8);
    glClearColor(1, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    GLubyte pixel[4];
    glReadPixels(4, 4, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
    assert(pixel[0] == 0 && pixel[1] == 255 && pixel[2] == 0 && pixel[3] == 255);

    glGenFramebuffers(1, &target);
    bindFramebuffer(GL_DRAW_FRAMEBUFFER, target);
    glGenTextures(1, &texture);
    glBindTexture(GL_TEXTURE_2D, texture);
    desktopTexImage(GL_TEXTURE_2D, 0, GL_R32F, 8, 8, 0, GL_RED, GL_FLOAT, NULL);
    glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);
    const char *list = (const char *)glGetString(GL_EXTENSIONS);
    assert(!hasGLExtension("XGL_EXT_color_buffer_float GL_EXT_color_buffer_float2", "GL_EXT_color_buffer_float"));
    if (hasGLExtension(list, "GL_EXT_color_buffer_float") || hasGLExtension(list, "GL_EXT_color_buffer_half_float"))
        assert(glCheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    desktopInteger(GL_DRAW_BUFFER0, &value);
    assert(value == GL_COLOR_ATTACHMENT0);
    desktopInteger(GL_DRAW_FRAMEBUFFER_BINDING, &value);
    assert((GLuint)value == target);
    desktopInteger(GL_READ_FRAMEBUFFER_BINDING, &value);
    assert(!value && glGetError() == GL_NO_ERROR);
    desktopDeleteFramebuffers(1, &target);
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &value);
    assert((GLuint)value == context->window);
    glReadPixels(4, 4, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
    assert(pixel[1] == 255 && glGetError() == GL_NO_ERROR);
    GLuint joined = compileDesktop(GL_FRAGMENT_SHADER, "#version 330\n#define GLES_OVER_GL\n", "\n",
        "#ifdef GLES_OVER_GL\n#error wrong branch\n#endif\nout vec4 c; void main(){c=vec4(1.);}!");
    glDeleteShader(joined);
    glFlush();
    NSOpenGLContext *shared = [[NSOpenGLContext alloc] initWithFormat:fmt shareContext:context];
    [shared makeCurrentContext];
    assert([NSOpenGLContext currentContext] == shared && glIsTexture(texture));
    assert(CGLGetParameter(cgl, 222, &value) == deckBadContext);
    [NSOpenGLContext clearCurrentContext];
    const uint32_t attrs[] = {5, 0};
    fmt = [[NSOpenGLPixelFormat alloc] initWithAttributes:attrs];
    context = [[NSOpenGLContext alloc] initWithFormat:fmt shareContext:nil];
    [context makeCurrentContext];
    assert(!strncmp((const char *)desktopString(GL_VERSION), "2.1", 3));
    GLuint legacy = compileDesktop(GL_FRAGMENT_SHADER, "#version 120\n", "#define USE_GLES_OVER_GL\n",
        "#ifndef USE_HIGHP_PRECISION\n#error wrong branch\n#endif\nvoid main(){gl_FragColor=vec4(1.);}!");
    glDeleteShader(legacy);
    [NSOpenGLContext clearCurrentContext];
    EAGLContext *native = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];
    assert([EAGLContext setCurrentContext:native]);
    assert(!strcmp((const char *)desktopString(GL_VERSION), (const char *)glGetString(GL_VERSION)));
    [EAGLContext setCurrentContext:nil];
    puts("PASS: Cocoa core/legacy shaders, pixel readback, separate read/draw targets, sharing and native ES");
}

static void testShader(void) {
    const char *parts[] = {
        "#version 120   \r\nvarying vec2 uv;\n",
        "void main() { gl_FragColor = vec4(uv, 0., 1.); }invalid"
    };
    GLint lengths[] = {-1, (GLint)strlen(parts[1]) - 7};
    GLuint shader = glCreateShader(GL_FRAGMENT_SHADER);
    shaderSource(shader, 2, parts, lengths);
    glCompileShader(shader);
    GLint ok;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    assert(ok);
    const char *native = "#version 300 es\nprecision mediump float; out vec4 color; void main(){color=vec4(0.);}";
    shaderSource(shader, 1, &native, NULL);
    char text[256];
    glGetShaderSource(shader, sizeof(text), NULL, text);
    // The simulator driver may terminate the last line with a newline.
    assert(!strncmp(text, native, strlen(native)));
    assert(text[strlen(native)] == 0 || !strcmp(text + strlen(native), "\n"));
    glDeleteShader(shader);
}

static void testDraw(NSOpenGLContext *ctx) {
    GLuint color, texture, vao, buffer;
    glGenFramebuffers(1, &ctx->window);
    glGenRenderbuffers(1, &color);
    glBindRenderbuffer(GL_RENDERBUFFER, color);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 8, 8);
    bindFramebuffer(GL_FRAMEBUFFER, 0);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, color);
    assert(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    drawBuffer(GL_BACK);
    GLint value = -1;
    getInteger(GL_FRAMEBUFFER_BINDING, &value);
    assert(!value);
    getInteger(0x0C01, &value);
    assert(value == GL_BACK);
    glViewport(0, 0, 8, 8);
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glGenVertexArrays(1, &vao);
    glBindVertexArray(vao);
    glGenBuffers(1, &buffer);
    glBindBuffer(GL_ARRAY_BUFFER, buffer);
    glGenTextures(1, &texture);
    glBindTexture(GL_TEXTURE_2D, texture);
    const GLubyte rgba[4] = {255, 0, 0, 255};
    texImage(GL_TEXTURE_2D, 0, 4, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    enable(GL_TEXTURE_2D);
    matrixMode(0x1701);
    loadIdentity();
    ortho(0, 8, 8, 0);
    pushMatrix();
    loadIdentity();
    popMatrix();
    matrixMode(0x1700);
    begin(7);
    texCoord(0, 0); vertex(0, 0);
    texCoord(1, 0); vertex(4, 0);
    texCoord(1, 1); vertex(4, 4);
    texCoord(0, 1); vertex(0, 4);
    end();
    disable(GL_TEXTURE_2D);
    GLubyte pixel[4];
    glReadPixels(1, 6, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
    assert(!memcmp(pixel, rgba, 4));
    glReadPixels(6, 1, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
    assert(!pixel[0] && !pixel[1] && !pixel[2]);
    glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &value);
    assert((GLuint)value == vao);
    glGetIntegerv(GL_ARRAY_BUFFER_BINDING, &value);
    assert((GLuint)value == buffer);
    glGetIntegerv(GL_CURRENT_PROGRAM, &value);
    assert(!value && glGetError() == GL_NO_ERROR);
}

static void testGetDoubleAndAliases(NSOpenGLContext *ctx) {
    (void)ctx;
    while (glGetError() != GL_NO_ERROR) {}
    glClearColor(0.25f, 0.5f, 0.75f, 1.0f);
    double color[6] = { -1, -1, -1, -1, 12345.0, 67890.0 };
    getDouble(GL_COLOR_CLEAR_VALUE, color);
    assert(fabs(color[0] - 0.25) < 1e-6 && fabs(color[1] - 0.5) < 1e-6 &&
           fabs(color[2] - 0.75) < 1e-6 && fabs(color[3] - 1.0) < 1e-6);
    assert(color[4] == 12345.0 && color[5] == 67890.0);

    glDepthRangef(0.1f, 0.9f);
    double range[3] = { -1, -1, 999.0 };
    getDouble(GL_DEPTH_RANGE, range);
    assert(fabs(range[0] - 0.1) < 1e-5 && fabs(range[1] - 0.9) < 1e-5 && range[2] == 999.0);

    glClearDepthf(0.5f);
    double depth[2] = { -1, 555.0 };
    getDouble(GL_DEPTH_CLEAR_VALUE, depth);
    assert(fabs(depth[0] - 0.5) < 1e-6 && depth[1] == 555.0);

    glViewport(1, 2, 7, 6);
    double vp[5] = { -1, -1, -1, -1, 777.0 };
    getDouble(GL_VIEWPORT, vp);
    assert(vp[0] == 1 && vp[1] == 2 && vp[2] == 7 && vp[3] == 6 && vp[4] == 777.0);

    double translated = -1;
    getDouble(0x0C01, &translated);
    assert(translated == GL_BACK);
    getDouble(GL_FRAMEBUFFER_BINDING, &translated);
    assert(translated == 0);
    getDouble(GL_MAJOR_VERSION, &translated);
    assert(translated == 2 || translated == 3);

    matrixMode(0x1701);
    loadIdentity();
    ortho6(0, 8, 8, 0, -1, 1);
    double proj[16] = {0};
    getDouble(0x0BA7, proj);
    assert(fabs(proj[0] - 0.25) < 1e-6 && fabs(proj[5] + 0.25) < 1e-6 &&
           fabs(proj[12] + 1.0) < 1e-6 && fabs(proj[13] - 1.0) < 1e-6 && proj[15] == 1.0);

    matrixMode(0x1700);
    loadIdentity();
    translatef(2.0f, 3.0f, 0.0f);
    scalef(2.0f, 1.0f, 1.0f);
    double mv[16] = {0};
    getDouble(0x0BA6, mv);
    assert(mv[0] == 2.0 && mv[5] == 1.0 && mv[12] == 2.0 && mv[13] == 3.0 && mv[15] == 1.0);

    double invalid[2] = { 42.0, 43.0 };
    getDouble(0xDEAD, invalid);
    assert(invalid[0] == 42.0 && invalid[1] == 43.0 && glGetError() == GL_INVALID_ENUM);

    // Verify EXT/ARB/APPLE aliases resolve through sharedGLImport.
    assert(sharedGLImport("glGetDoublev") == getDouble);
    assert(sharedGLImport("glGenerateMipmapEXT") == glGenerateMipmap);
    assert(sharedGLImport("glBlitFramebufferEXT") == glBlitFramebuffer);
    assert(sharedGLImport("glBindFramebufferARB") == bindFramebuffer);
    assert(sharedGLImport("glDeleteFramebuffersARB") == desktopDeleteFramebuffers);
    assert(sharedGLImport("glBindVertexArrayAPPLE") == glBindVertexArray);
    assert(sharedGLImport("glActiveTextureARB") == glActiveTexture);
    assert(sharedGLImport("glBindBufferARB") == glBindBuffer);
    assert(sharedGLImport("glDrawBuffersARB") == drawBuffers);
    assert(sharedGLImport("glBlendEquationEXT") == glBlendEquation);
    assert(sharedGLImport("glDrawArraysInstancedARB") == glDrawArraysInstanced);

    // Verify vertex-colored immediate-mode geometry renders accurately.
    glViewport(0, 0, 8, 8);
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    loadIdentity();
    disable(GL_TEXTURE_2D);
    begin(7);
    color4ub(0, 255, 128, 255);
    vertex2i(0, 0);
    vertex2i(8, 0);
    vertex2i(8, 8);
    vertex2i(0, 8);
    end();
    color4f(1, 1, 1, 1);
    GLubyte tinted[4] = {0};
    glReadPixels(4, 4, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, tinted);
    assert(tinted[0] == 0 && tinted[1] == 255 && tinted[2] == 128 && tinted[3] == 255);
    assert(glGetError() == GL_NO_ERROR);
    puts("PASS: glGetDoublev canary bounds, matrices, aliases, and tinted immediate mode");
}

static void testLegacyCompatOptIn(void) {
    runnerGL = NO;
    DeckSetLegacyGL(NO);
    const uint32_t empty[] = {0};
    const uint32_t msaa[] = {5, 55, 1, 56, 4, 0};
    const uint32_t gl41[] = {5, 99, 0x4100, 0};
    assert(![[NSOpenGLPixelFormat alloc] initWithAttributes:empty]);
    assert(![[NSOpenGLPixelFormat alloc] initWithAttributes:msaa]);
    assert(![[NSOpenGLPixelFormat alloc] initWithAttributes:gl41]);
    assert(!DeckWindowGLImport("glBegin"));

    DeckSetLegacyGL(YES);
    assert(DeckLegacyGLEnabled());
    NSOpenGLPixelFormat *fEmpty = [[NSOpenGLPixelFormat alloc] initWithAttributes:empty];
    NSOpenGLPixelFormat *fMSAA = [[NSOpenGLPixelFormat alloc] initWithAttributes:msaa];
    NSOpenGLPixelFormat *f41 = [[NSOpenGLPixelFormat alloc] initWithAttributes:gl41];
    assert(fEmpty && fEmpty.profile == DeckGLLegacy);
    assert(fMSAA && fMSAA.profile == DeckGLLegacy);
    assert(f41 && f41.profile == DeckGLCore);
    assert(DeckWindowGLImport("glBegin") == begin);
    assert(DeckWindowGLImport("glOrtho") == ortho6);
    assert(DeckWindowGLImport("glGetDoublev") == getDouble);
    assert(!DeckUsesRunnerGL());
    DeckSetLegacyGL(NO);
    puts("PASS: opt-in desktop OpenGL compat pixel formats and immediate mode without runnerGL");
}

int main(void) {
    @autoreleasepool {
        testWindow();
        testLegacyCompatOptIn();
        const uint32_t attrs[] = {0};
        assert(![[NSOpenGLPixelFormat alloc] initWithAttributes:attrs]);
        assert(DeckRunnerGLImport("glBegin") && DeckRunnerGLImport("glBindFramebufferEXT"));
        assert(!DeckRunnerGLImport("glUnrelated"));
        NSOpenGLPixelFormat *fmt = [[NSOpenGLPixelFormat alloc] initWithAttributes:attrs];
        NSOpenGLContext *ctx = [[NSOpenGLContext alloc] initWithFormat:fmt shareContext:nil];
        [ctx makeCurrentContext];
        assert(ctx && [NSOpenGLContext currentContext] == ctx);
        testShader();
        testDraw(ctx);
        testGetDoubleAndAliases(ctx);
        [NSOpenGLContext clearCurrentContext];
        assert(![NSOpenGLContext currentContext] && ![EAGLContext currentContext]);
        puts("PASS: desktop GL context, shader spans, framebuffer, textured quad and restored bindings");
    }
}
