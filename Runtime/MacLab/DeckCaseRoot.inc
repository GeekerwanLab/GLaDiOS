// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// An iOS app can read its game but cannot enumerate the parents of its
// container. Start within the verified directory for exact descendants.
// The resolver still checks every component below it and never changes
// which operations or errors are eligible for a retry.
#include <stdlib.h>

static char deckReadRoot[PATH_MAX];

void DeckSetReadRoot(const char *directory) {
    if (!directory || *directory != '/' || !directory[1] || strlen(directory) >= sizeof deckReadRoot) return;
    strlcpy(deckReadRoot, directory, sizeof deckReadRoot);
}

static bool deckHasContainerAlias(const char *path) {
    return !strncmp(path, "/private/var/", 13) || !strncmp(path, "/private/tmp/", 13);
}

static size_t deckReadStart(const char *path) {
    const char *root = deckReadRoot;
    if (!*root || !path || *path != '/') return 0;
    // Foundation and realpath can spell the same container differently.
    if (deckHasContainerAlias(root) && !strncmp(path, root + 8, 5)) root += 8;
    size_t length = strlen(root);
    if (strncmp(path, root, length) || path[length] != '/' || strstr(path + length, "/../")) return 0;
    return length;
}

// GameMaker converts a /private/var resource path to an empty filename.
// Only expose Foundation's shorter spelling when it resolves to the exact
// bundle under the sealed install. Image loading still uses physical paths.
bool DeckUseRunnerBundleAlias(const char *path) {
    if (!deckReadStart(path) || !deckHasContainerAlias(path)) return false;
    char resolved[PATH_MAX];
    return realpath(path + 8, resolved) && !strcmp(resolved, path);
}
