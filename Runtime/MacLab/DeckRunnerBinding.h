// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <string.h>

// Only the desktop runner needs replacements for functions that GLES
// also exports (in particular glBindFramebuffer and the ES 1 matrix API).
// Do not interpose on another library's exports or a carried game image.
static void *DeckRunnerGLBinding(const char *library, const char *name, NSBundle *bundle) {
    if (strcmp(library, "/System/Library/Frameworks/OpenGL.framework/Versions/A/OpenGL") &&
        strcmp(library, "/System/Library/Frameworks/OpenGL.framework/OpenGL")) return NULL;
    if (![bundle.bundleIdentifier isEqual:@"com.tobyfox.deltarune"] ||
        ![bundle.infoDictionary[@"CFBundleExecutable"] isEqual:@"Mac_Runner"] ||
        ![bundle.infoDictionary[@"NSPrincipalClass"] isEqual:@"YYApplication"]) return NULL;
    void *(*resolveGL)(const char *) = dlsym(RTLD_DEFAULT, "DeckRunnerGLImport");
    return resolveGL ? resolveGL(name) : NULL;
}
