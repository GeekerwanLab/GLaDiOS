// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#pragma once
#include "GuestImage.h"
#include <string.h>

// Called only after normal resolution of the game's own libraries. A weak
// load command may refer to an optional codec at a developer-only path.
// Absence is never permission to open that path, guess a replacement or
// ask the host for the same basename. Keep platform adapters unchanged.
static inline bool DeckOptionalDylib(const GuestImage *image, size_t index) {
    if (!image || index >= image->dylib_count || !image->dylib_weak[index]) return false;
    const char *name = image->dylibs[index];
    if (!name || !strncmp(name, "/usr/lib/", 9) || !strncmp(name, "/System/Library/", 16)) return false;
    if (*name != '/' && strncmp(name, "@rpath/", 7)) return false;
    if (strstr(name, "/../") || strstr(name, "/./") || strstr(name, "//")) return false;
    const char *leaf = strrchr(name, '/') + 1;
    size_t n = strlen(leaf);
    return n > 9 && !strncmp(leaf, "lib", 3) && !strcmp(leaf + n - 6, ".dylib");
}

// An absent private library cannot supply strong references. Do not let
// hooks, other images, system symbols or generic stubs answer for it.
static inline bool DeckAbsentDylib(const GuestImage *image, void *const *hosts,
                                   const void *absent, int ordinal) {
    if (!image || !hosts || !absent || ordinal < 1 || (size_t)ordinal > image->dylib_count) return false;
    return hosts[ordinal - 1] == absent && DeckOptionalDylib(image, (size_t)ordinal - 1);
}
