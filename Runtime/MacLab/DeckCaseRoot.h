// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once
#include "GuestPaths.h"

typedef enum { DeckReadDefault, DeckReadRunner, DeckReadUnreal, DeckReadStray } DeckReadPolicy;
void DeckSetReadRoot(const char *directory, DeckReadPolicy policy);
bool DeckUsesUnrealReads(void);
bool DeckUsesStrayProfile(void);
bool DeckUseRunnerBundleAlias(const char *path);
bool DeckCaseWorkingDirectory(const char *path);
bool DeckCaseLibrary(const GPFiles *files, const char *path, char *found, size_t size);

#ifdef __OBJC__
#import <Foundation/Foundation.h>
#include <limits.h>
#include <unistd.h>
static inline DeckReadPolicy DeckReadPolicyForProgram(uint32_t app, NSString *program, BOOL unreal) {
    if (app == 1690940 && [program hasSuffix:@".app/Contents/MacOS/Mac_Runner"])
        return DeckReadRunner;
    if (app == 1332010 && [program hasSuffix:@"/Stray.app/Contents/MacOS/Stray-Mac-Shipping"])
        return DeckReadStray;
    if (unreal) {
        NSString *macOS = program.stringByDeletingLastPathComponent;
        NSString *bundle = macOS.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        if ([macOS hasSuffix:@"/Contents/MacOS"] && [bundle.pathExtension.lowercaseString isEqual:@"app"])
            return DeckReadUnreal;
    }
    return DeckReadDefault;
}

// Called only after the normal Steam image and dependency checks and chdir.
// Match the POSIX namespace used by the loader, not a display or bundle name.
static inline void DeckConfigureReadRoot(uint32_t app, NSString *program, NSDictionary *images, BOOL unreal) {
    char physical[PATH_MAX];
    if (!program || !images[program] || !getcwd(physical, sizeof physical)) return;
    NSString *root = [NSString stringWithUTF8String:physical];
    if (!root || ![program hasPrefix:[root stringByAppendingString:@"/"]]) return;
    DeckSetReadRoot(physical, DeckReadPolicyForProgram(app, program, unreal));
}
#endif
