// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Desktop GL entry points for NSOpenGL windows. Native ES dispatch is
// untouched. Keep fixed-function runner emulation in its own import table.
static const GLubyte windowExtensions[] = "GL_ARB_framebuffer_object";
static const GLubyte *desktopString(GLenum key) {
    NSOpenGLContext *context = NSOpenGLContext.currentContext;
    if (!context) return glGetString(key);
    BOOL core = context.pixelFormat.profile == DeckGLCore;
    switch (key) {
        case GL_VERSION: return (const GLubyte *)(core ? "3.3 GLaDiOS ES" : "2.1 GLaDiOS ES");
        case GL_SHADING_LANGUAGE_VERSION: return (const GLubyte *)(core ? "3.30" : "1.20");
        case GL_EXTENSIONS: return windowExtensions;
        default: return glGetString(key);
    }
}
static const GLubyte *desktopStringi(GLenum key, GLuint index) {
    if (key == GL_EXTENSIONS && NSOpenGLContext.currentContext) return index ? NULL : windowExtensions;
    return glGetStringi(key, index);
}
static void desktopInteger(GLenum key, GLint *out) {
    const GLenum profileMask = 0x9126; // GL_CONTEXT_PROFILE_MASK
    if (key == GL_NUM_EXTENSIONS || key == GL_MAJOR_VERSION || key == GL_MINOR_VERSION || key == profileMask) {
        NSOpenGLContext *context = NSOpenGLContext.currentContext;
        if (context && out) {
            BOOL core = context.pixelFormat.profile == DeckGLCore;
            if (key == GL_NUM_EXTENSIONS) *out = 1;
            else if (key == profileMask) *out = core ? 1 : 2;
            else *out = core ? 3 : (key == GL_MAJOR_VERSION ? 2 : 1);
            return;
        }
    }
    getInteger(key, out);
}

// Godot generates a version line followed by separately sized source
// fragments. Replace only the desktop preamble and standalone backend flag.
// No edits to the application's strings, including non-terminated spans.
static void desktopShader(GLuint shader, GLsizei count, const GLchar *const *strings, const GLint *lengths) {
    if (!NSOpenGLContext.currentContext || count <= 0 || count > 1024 || !strings || !strings[0]) {
        glShaderSource(shader, count, strings, lengths);
        return;
    }
    const char *p = strings[0];
    size_t n = lengths && lengths[0] >= 0 ? (size_t)lengths[0] : strlen(p);
    const char *nl = n <= INT_MAX ? memchr(p, '\n', n) : NULL;
    if (!nl || nl - p < 12 || memcmp(p, "#version ", 9) || !p[12] || !strchr(" \t\r\n", p[12])) {
        glShaderSource(shader, count, strings, lengths);
        return;
    }
    bool legacy = !memcmp(p + 9, "120", 3) || !memcmp(p + 9, "110", 3);
    bool modern = !memcmp(p + 9, "330", 3) || !memcmp(p + 9, "150", 3);
    if (!modern && !legacy) {
        glShaderSource(shader, count, strings, lengths);
        return;
    }
    const GLchar *parts[count + 2];
    GLint sizes[count + 2];
    parts[0] = legacy ?
        "#version 100\n#extension GL_OES_standard_derivatives : enable\nprecision highp float; precision highp int;\n" :
        "#version 300 es\nprecision highp float; precision highp int; precision highp sampler2D;"
        " precision highp samplerCube; precision highp sampler2DArray;\n";
    sizes[0] = -1;
    const char *flag = legacy ? "#define USE_GLES_OVER_GL\n" : "#define GLES_OVER_GL\n";
    const char *replacement = legacy ? "#define USE_HIGHP_PRECISION\n" : "\n";
    size_t flagLength = strlen(flag);
    // Some loaders join the version and the desktop flag into one span.
    size_t offset = nl + 1 - p;
    GLsizei used = 1;
    if (n - offset >= flagLength && !memcmp(p + offset, flag, flagLength)) {
        parts[used] = replacement;
        sizes[used++] = -1;
        offset += flagLength;
    }
    parts[used] = p + offset;
    sizes[used++] = (GLint)(n - offset);
    for (int i = 1; i < count; ++i) {
        const char *str = strings[i];
        GLint length = lengths ? lengths[i] : -1;
        if (str && (length < 0 ? strlen(str) : (size_t)length) == flagLength && !memcmp(str, flag, flagLength)) {
            str = replacement;
            length = -1;
        }
        parts[used] = str;
        sizes[used++] = length;
    }
    glShaderSource(shader, used, parts, sizes);
}

// Deleting a bound FBO implicitly rebinds zero. Restore the corresponding
// window binding on each affected target, leaving the other target alone.
static void desktopDeleteFramebuffers(GLsizei count, const GLuint *names) {
    glDeleteFramebuffers(count, names);
    NSOpenGLContext *context = NSOpenGLContext.currentContext;
    if (!context || !context->window || count <= 0) return;
    GLint draw, read;
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &draw);
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &read);
    if (!draw) glBindFramebuffer(GL_DRAW_FRAMEBUFFER, context->window);
    if (!read) glBindFramebuffer(GL_READ_FRAMEBUFFER, context->window);
}
static bool hasGLExtension(const char *list, const char *name) {
    size_t length = strlen(name);
    for (const char *p = list; p && (p = strstr(p, name)); p += length)
        if ((p == list || p[-1] == ' ') && (!p[length] || p[length] == ' ')) return true;
    return false;
}
static void desktopTexImage(GLenum target, GLint level, GLint internal, GLsizei width, GLsizei height,
                            GLint border, GLenum format, GLenum type, const void *pixels) {
    // Godot's luminance targets need a renderable channel. Keep input data
    // at full precision, including offset zero into a pixel unpack buffer.
    if (target == GL_TEXTURE_2D && internal == GL_R32F && format == GL_RED && type == GL_FLOAT &&
        !pixels && NSOpenGLContext.currentContext) {
        GLint buffer = 0;
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, &buffer);
        const char *extensions = (const char *)glGetString(GL_EXTENSIONS);
        if (!buffer && !hasGLExtension(extensions, "GL_EXT_color_buffer_float") &&
            hasGLExtension(extensions, "GL_EXT_color_buffer_half_float")) {
            internal = GL_R16F;
            type = GL_HALF_FLOAT;
        }
    }
    texImage(target, level, internal, width, height, border, format, type, pixels);
}
static void desktopPolygonMode(GLenum face, GLenum mode) {
    // ES already fills triangles. Point and line rasterization modes are unsupported.
    (void)face;
    (void)mode;
}
void *DeckWindowGLImport(const char *name) {
    static const struct { const char *name; void *function; } entries[] = {
        {"glGetString", desktopString}, {"glGetStringi", desktopStringi},
        {"glDeleteFramebuffers", desktopDeleteFramebuffers}, {"glDeleteFramebuffersEXT", desktopDeleteFramebuffers},
        {"glGetIntegerv", desktopInteger}, {"glShaderSource", desktopShader},
        {"glPolygonMode", desktopPolygonMode}, {"glTexImage2D", desktopTexImage}
    };
    for (size_t i = 0; i < sizeof(entries) / sizeof(*entries); i++)
        if (!strcmp(name, entries[i].name)) return entries[i].function;
    void *shared = sharedGLImport(name);
    if (shared) return shared;
    return atomic_load(&legacyGL) ? DeckLegacyGLImport(name) : NULL;
}
