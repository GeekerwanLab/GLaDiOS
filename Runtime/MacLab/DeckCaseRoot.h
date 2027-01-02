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
static inline DeckReadPolicy DeckReadPolicyForProgram(uint32_t app, NSString *program) {
    // DELTARUNE and its Chapters 1 & 2 demo use the same GameMaker entry point.
    if ((app == 1671210 || app == 1690940) && [program hasSuffix:@".app/Contents/MacOS/Mac_Runner"])
        return DeckReadRunner;
    if (app == 1332010 && [program hasSuffix:@"/Stray.app/Contents/MacOS/Stray-Mac-Shipping"])
        return DeckReadStray;
    return DeckReadDefault;
}

// The engine can supply a default but cannot override a program's profile.
static inline DeckReadPolicy DeckReadPolicyForLayout(uint32_t app, NSString *program, BOOL unreal) {
    DeckReadPolicy policy = DeckReadPolicyForProgram(app, program);
    if (policy != DeckReadDefault || !unreal) return policy;
    NSString *macOS = program.stringByDeletingLastPathComponent;
    NSString *bundle = macOS.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    return [macOS hasSuffix:@"/Contents/MacOS"] && [bundle.pathExtension.lowercaseString isEqual:@"app"]
        ? DeckReadUnreal : DeckReadDefault;
}

// Generalize GameMaker bundle alias resolution while preserving explicit rules.
static inline DeckReadPolicy DeckReadPolicyForRunner(uint32_t app, NSString *program, BOOL unreal, BOOL runner) {
    DeckReadPolicy policy = DeckReadPolicyForProgram(app, program);
    if (policy != DeckReadDefault) return policy;
    if (runner) {
        NSString *macOS = program.stringByDeletingLastPathComponent;
        NSString *bundle = macOS.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        if ([macOS hasSuffix:@"/Contents/MacOS"] && [bundle.pathExtension.lowercaseString isEqual:@"app"])
            return DeckReadRunner;
    }
    return DeckReadPolicyForLayout(app, program, unreal);
}

// Called only after the normal Steam image and dependency checks and chdir.
// Match the POSIX namespace used by the loader, not a display or bundle name.
static inline void DeckConfigureReadRoot(uint32_t app, NSString *program, NSDictionary *images, BOOL unreal) {
    char physical[PATH_MAX];
    if (!program || !images[program] || !getcwd(physical, sizeof physical)) return;
    NSString *root = [NSString stringWithUTF8String:physical];
    if (!root || ![program hasPrefix:[root stringByAppendingString:@"/"]]) return;
    BOOL runner = NO;
    NSString *macOS = program.stringByDeletingLastPathComponent;
    if ([macOS hasSuffix:@"/Contents/MacOS"]) {
        NSString *plist = [macOS.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Info.plist"];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plist];
        runner = [info[@"NSPrincipalClass"] isEqual:@"YYApplication"];
    }
    DeckSetReadRoot(physical, DeckReadPolicyForRunner(app, program, unreal, runner));
}
#endif
