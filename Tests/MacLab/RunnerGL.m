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
#include "DeckRunnerGL.inc"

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

int main(void) {
    @autoreleasepool {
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
        [NSOpenGLContext clearCurrentContext];
        assert(![NSOpenGLContext currentContext] && ![EAGLContext currentContext]);
        puts("PASS: desktop GL context, shader spans, framebuffer, textured quad and restored bindings");
    }
}
