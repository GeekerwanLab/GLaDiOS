// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once
#import "DeckInput.h"

// Only used by the library player. A disappearing scene must never retarget
// a game or a dialog to an unrelated window, e.g. a TV presentation.
static inline NSArray<UIWindowScene *> * _Nonnull DeckPlayerScenes(void) {
    if (!NSThread.isMainThread) return @[];
    Class<DeckSessionBridge> host = (Class)NSClassFromString(@"DeckMacSession");
    if (![host respondsToSelector:@selector(deckLaunchScene)]) return @[];
    UIWindowScene *scene = [host deckLaunchScene];
    if (!scene || scene.activationState == UISceneActivationStateUnattached ||
        [scene.session.role isEqualToString:UIWindowSceneSessionRoleExternalDisplayNonInteractive]) return @[];
    return @[scene];
}
