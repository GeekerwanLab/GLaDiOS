// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <string.h>
#include <stdlib.h>
#include <stdatomic.h>

static void *DeckOpenGLES(void) {
    static void *es;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        es = dlopen("/System/Library/Frameworks/OpenGLES.framework/OpenGLES", RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    });
    return es;
}

#include "DeckGLBuffer.h"
static void *DeckMapGLBuffer(uint32_t target, uint32_t access) {
    static DeckGLQuery query;
    static DeckGLMapRange map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *es = DeckOpenGLES();
        if (es) {
            query = (DeckGLQuery)dlsym(es, "glGetBufferParameteriv");
            map = (DeckGLMapRange)dlsym(es, "glMapBufferRange");
        }
    });
    return DeckMapBufferRange(query, map, target, access);
}

static bool DeckSystemGLPath(const char *path) {
    return path && (!strcmp(path, "/System/Library/Frameworks/OpenGL.framework/OpenGL") ||
                    !strcmp(path, "/System/Library/Frameworks/OpenGL.framework/Versions/A/OpenGL") ||
                    !strcmp(path, "/System/Library/Frameworks/OpenGL.framework/Versions/Current/OpenGL"));
}

static bool DeckIsGameMakerBundle(NSBundle *bundle) {
    return [bundle.infoDictionary[@"NSPrincipalClass"] isEqual:@"YYApplication"];
}

static bool DeckLegacyGLActive(void) {
    BOOL (*enabled)(void) = (BOOL (*)(void))dlsym(RTLD_DEFAULT, "DeckLegacyGLEnabled");
    if (enabled) return enabled();
    const char *env = getenv("GLADIOS_MAC_LEGACY_GL");
    return env && !strcmp(env, "1");
}

// The runner also needs the immediate-mode splash and its own matrix API.
// Match any GameMaker Mac bundle (NSPrincipalClass == YYApplication), never
// ordinary Cocoa windows or carried libraries.
static void *DeckRunnerGLBinding(const char *library, const char *name, NSBundle *bundle) {
    if (!DeckSystemGLPath(library) || !DeckIsGameMakerBundle(bundle)) return NULL;
    void *(*resolveGL)(const char *) = dlsym(RTLD_DEFAULT, "DeckRunnerGLImport");
    return resolveGL ? resolveGL(name) : NULL;
}

// GLAD loads the framework a second time by its canonical system name.
// Keep its desktop overrides out of direct OpenGLES and global lookups.
static char deckWindowGLHandle;
static bool DeckWindowFunction(const char *name) {
    if (!name) return false;
    if (!strncmp(name, "CGL", 3)) return true;
    if (name[0] == 'g' && name[1] == 'l' && name[2] >= 'A' && name[2] <= 'Z') return true;
    return DeckLegacyGLActive() && name[0] == 'g' && name[1] == 'l' && name[2] == 'u' &&
           name[3] >= 'A' && name[3] <= 'Z';
}
static void *DeckWindowOverride(const char *name) {
    if (!DeckWindowFunction(name)) return NULL;
    if (!strcmp(name, "glMapBuffer") || !strcmp(name, "glMapBufferARB")) return (void *)DeckMapGLBuffer;
    void *(*resolve)(const char *) = dlsym(RTLD_DEFAULT, name[0] == 'C' ? "DeckContextGLImport" : "DeckWindowGLImport");
    return resolve ? resolve(name) : NULL;
}
static void *DeckWindowBinding(const char *name) {
    if (!DeckWindowFunction(name)) return NULL;
    void *function = DeckWindowOverride(name);
    if (function || name[0] == 'C') return function;
    void *es = DeckOpenGLES();
    return es ? dlsym(es, name) : NULL;
}

// Some Cocoa loops locate OpenGL by bundle identifier before they create
// NSApplication. Present the system's real ES framework for this lookup.
static _Atomic(CFBundleRef) deckGraphics;
static CFBundleRef DeckGraphicsBundle(CFStringRef identifier) {
    if (!identifier) return NULL;
    if (!CFEqual(identifier, CFSTR("com.apple.opengl")))
        return CFBundleGetBundleWithIdentifier(identifier);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!DeckOpenGLES()) return;
        // The simulator's framework lives below its runtime root. Prefer
        // the loaded framework's identity over a device filesystem path.
        CFBundleRef bundle = CFBundleGetBundleWithIdentifier(CFSTR("com.apple.opengles"));
        if (bundle) CFRetain(bundle);
        else {
            NSURL *url = [NSURL fileURLWithPath:@"/System/Library/Frameworks/OpenGLES.framework" isDirectory:YES];
            bundle = CFBundleCreate(kCFAllocatorDefault, (__bridge CFURLRef)url);
        }
        atomic_store(&deckGraphics, bundle);
    });
    return atomic_load(&deckGraphics);
}

static void *DeckGraphicsFunction(CFBundleRef bundle, CFStringRef function) {
    if (!bundle || !function) return NULL;
    if (bundle == atomic_load(&deckGraphics)) {
        char name[128];
        if (CFStringGetCString(function, name, sizeof name, kCFStringEncodingASCII) &&
            CFStringGetLength(function) == (CFIndex)strlen(name) && DeckWindowFunction(name))
            return DeckWindowBinding(name);
    }
    return CFBundleGetFunctionPointerForName(bundle, function);
}
