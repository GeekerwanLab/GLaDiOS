// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// An iOS app can read its game but cannot enumerate the parents of its
// container. Start within the verified directory for exact descendants.
// The resolver still checks every component below it and never changes
// which operations or errors are eligible for a retry.
#include "DeckCaseRoot.h"
#include <stdlib.h>
#include <unistd.h>

static char deckReadRoot[PATH_MAX];
static DeckReadPolicy deckReadPolicy;

void DeckSetReadRoot(const char *directory, DeckReadPolicy policy) {
    if (!directory || *directory != '/' || !directory[1] || strlen(directory) >= sizeof deckReadRoot) return;
    deckReadPolicy = policy;
    strlcpy(deckReadRoot, directory, sizeof deckReadRoot);
}

bool DeckUsesUnrealReads(void) {
    return deckReadPolicy == DeckReadUnreal || deckReadPolicy == DeckReadStray;
}

bool DeckUsesStrayProfile(void) {
    return deckReadPolicy == DeckReadStray;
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
    if (strncmp(path, root, length) || path[length] != '/') return 0;
    const char *tail = path + length;
    size_t count = strlen(tail);
    if (strstr(tail, "/../") || (count >= 3 && !strcmp(tail + count - 3, "/.."))) return 0;
    return length;
}

// An exact spelling was already tried by the guest. When skipping the
// inaccessible container parents, keep directory searches and the final
// read inside the installation, including after resolving framework links.
static bool deckReadTarget(const char *path) {
    char resolved[PATH_MAX];
    return realpath(path, resolved) && (!strcmp(resolved, deckReadRoot) || deckReadStart(resolved));
}

// GameMaker converts a /private/var resource path to an empty filename.
// Only expose Foundation's shorter spelling when it resolves to the exact
// bundle under the sealed install. Image loading still uses physical paths.
bool DeckUseRunnerBundleAlias(const char *path) {
    if (deckReadPolicy != DeckReadRunner || !deckReadStart(path) || !deckHasContainerAlias(path)) return false;
    char resolved[PATH_MAX];
    return realpath(path + 8, resolved) && !strcmp(resolved, path);
}

// Both names must resolve to the same directory in the sealed installation.
// The engine may chdir into the bundle before probing its volume.
bool DeckCaseWorkingDirectory(const char *path) {
    char physical[PATH_MAX], current[PATH_MAX];
    return DeckUsesUnrealReads() && path && *path == '/' &&
           realpath(path, physical) && (!strcmp(physical, deckReadRoot) || deckReadStart(physical)) &&
           getcwd(current, sizeof current) && !strcmp(physical, current);
}

// A relative dlopen can spell an engine library differently from its
// actual name. Resolve the directory exactly (including "..") before
// listing anything. Only the leaf can vary, and the caller must still find
// the resulting full path in the set of already placed images.
bool DeckCaseLibrary(const GPFiles *files, const char *path, char *found, size_t size) {
    if (!DeckUsesUnrealReads() || !path || *path == '/' || *path == '@') return false;
    const char *leaf = strrchr(path, '/');
    if (!leaf || strlen(leaf) <= 7 || strcmp(leaf + strlen(leaf) - 6, ".dylib")) return false;
    char directory[PATH_MAX], physical[PATH_MAX];
    if (strlcpy(directory, path, sizeof directory) >= sizeof directory) return false;
    directory[leaf - path] = 0;
    if (!realpath(directory, physical) || strlcat(physical, leaf, sizeof physical) >= sizeof physical ||
        !deckReadStart(physical)) return false;
    return gp_case_insensitive(files, physical, found, size);
}
