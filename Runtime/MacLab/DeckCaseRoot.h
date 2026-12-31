// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once
#include "GuestPaths.h"

typedef enum { DeckReadDefault, DeckReadRunner, DeckReadStray } DeckReadPolicy;
void DeckSetReadRoot(const char *directory, DeckReadPolicy policy);
bool DeckUsesStrayProfile(void);
bool DeckUseRunnerBundleAlias(const char *path);
bool DeckCaseWorkingDirectory(const char *path);
bool DeckCaseLibrary(const GPFiles *files, const char *path, char *found, size_t size);

#ifdef __OBJC__
#import <Foundation/Foundation.h>
static inline DeckReadPolicy DeckReadPolicyForProgram(uint32_t app, NSString *program) {
    // DELTARUNE and its Chapters 1 & 2 demo use the same GameMaker entry point.
    if ((app == 1671210 || app == 1690940) && [program hasSuffix:@".app/Contents/MacOS/Mac_Runner"])
        return DeckReadRunner;
    if (app == 1332010 && [program hasSuffix:@"/Stray.app/Contents/MacOS/Stray-Mac-Shipping"])
        return DeckReadStray;
    return DeckReadDefault;
}
#endif
