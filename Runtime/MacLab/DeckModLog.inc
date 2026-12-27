// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Sultan's Game uses a desktop home-relative directory for mod logs.
// iOS does not allow new folders at the root of the application container.
// Limit the translation to the verified IL2CPP image. No change to HOME,
// the working directory, Application Support or a game's data paths.
#include <stdarg.h>
#include <errno.h>
#include <string.h>
#include <strings.h>
#include <limits.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

static char deckLogHome[PATH_MAX], deckLogImage[PATH_MAX];
static const char *DeckLogNormalized(const char *path) {
    return path && !strncmp(path, "/private/var/", 13) ? path + 8 : path;
}

static void DeckConfigureModLog(uint32_t app, NSString *program, NSDictionary *hashes, NSString *home) {
    deckLogImage[0] = 0;
    if (app != 3117820 || ![program hasSuffix:@"/Contents/MacOS/Sultan's Game"] ||
        !hashes[program] || !home.isAbsolutePath || home.length < 2) return;
    NSString *contents = program.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSString *image = [contents stringByAppendingPathComponent:@"Frameworks/GameAssembly.dylib"];
    struct stat info;
    // Leave a pre-existing desktop tree entirely alone.
    if (!hashes[image] || !lstat([home stringByAppendingPathComponent:@"DoubleCross"].fileSystemRepresentation, &info) ||
        errno != ENOENT || ![home getFileSystemRepresentation:deckLogHome maxLength:sizeof deckLogHome]) return;
    if (![image getFileSystemRepresentation:deckLogImage maxLength:sizeof deckLogImage]) deckLogImage[0] = 0;
}

typedef struct {
    int level;
    const char *leaf;
} DeckLogRequest;

// Only the directory chain and immediate .log files are recognized. In
// particular, neither parent references nor other children are rewritten.
static DeckLogRequest DeckLogTarget(const char *path) {
    DeckLogRequest none = {0};
    if (!deckLogImage[0] || !path || *path != '/') return none;
    path = DeckLogNormalized(path);
    const char *home = DeckLogNormalized(deckLogHome);
    size_t prefix = strlen(home);
    if (strncmp(path,home,prefix) || path[prefix] != '/') return none;
    path += prefix + 1;
    // The directory uses the identifier component, not the display name.
    const char *keys[] = {"DoubleCross", "SultansGame", "ModLog"};
    const char *dirs[] = {"GLaDiOS", "3117820", "ModLog"};
    for (int i = 0; i < 3; i++) {
        const char *slash = strchr(path,'/');
        size_t n = slash ? (size_t)(slash - path) : strlen(path);
        if (strlen(keys[i]) != n || strncasecmp(path,keys[i],n)) return none;
        if (!slash || !slash[1]) return (DeckLogRequest){i + 1,dirs[i]};
        path = slash + 1;
    }
    size_t n = strlen(path);
    if (n <= 4 || n > NAME_MAX || path[0] == '.' || strchr(path,'/') || strchr(path,'\\') ||
        strcasecmp(path+n-4,".log")) return none;
    return (DeckLogRequest){4,path};
}

// Walk from the application's own home one directory at a time. Links in
// the log tree must never become a way to write to an unrelated folder.
static int DeckLogParent(int level, bool create) {
    const char *parents[] = {"Library", "Logs", "GLaDiOS", "3117820", "ModLog"};
    const int options = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
    int fd = open(deckLogHome,options);
    for (int i = 0; fd >= 0 && i <= level; i++) {
        int next = openat(fd,parents[i],options);
        if (next < 0 && create && i && errno == ENOENT &&
            (!mkdirat(fd,parents[i],0700) || errno == EEXIST)) next = openat(fd,parents[i],options);
        int saved = errno;
        close(fd);
        errno = saved;
        fd = next;
    }
    return fd;
}

static int DeckLogFinish(int fd, int result) {
    int saved = errno;
    if (fd >= 0) close(fd);
    errno = saved;
    return result;
}

static int (*deckLogOpen)(const char *, int, ...);
static int (*deckLogMkdir)(const char *, mode_t);
static int (*deckLogStat)(const char *, struct stat *);
static int (*deckLogLstat)(const char *, struct stat *);
static int (*deckLogAccess)(const char *, int);

static int DeckLogOpen(const char *path, int flags, ...) {
    int mode = 0;
    if (flags & O_CREAT) {
        va_list args;
        va_start(args,flags);
        mode = va_arg(args,int);
        va_end(args);
    }
    DeckLogRequest request = DeckLogTarget(path);
    if (request.level != 4) return deckLogOpen(path,flags,mode);
    int parent = DeckLogParent(request.level,false);
    if (parent < 0) return -1;
    // Inspect the opened object before truncation. A log must be a
    // regular file with one link, including on repeated launches.
    if ((flags & O_TRUNC) && (flags & O_ACCMODE) == O_RDONLY) {
        errno = EINVAL;
        return DeckLogFinish(parent,-1);
    }
    int fd = openat(parent,request.leaf,(flags & ~O_TRUNC) | O_NOFOLLOW | O_NONBLOCK,mode & 0600);
    if (fd < 0) return DeckLogFinish(parent,-1);
    struct stat info;
    int error = 0;
    if (fstat(fd,&info)) error = errno;
    else if (!S_ISREG(info.st_mode) || info.st_nlink != 1) error = EACCES;
    else if (!(flags & O_NONBLOCK)) {
        int current = fcntl(fd,F_GETFL);
        if (current == -1 || fcntl(fd,F_SETFL,current & ~O_NONBLOCK)) error = errno;
    }
    if (!error && (flags & O_TRUNC) && ftruncate(fd,0)) error = errno;
    if (error) {
        close(fd);
        errno = error;
        fd = -1;
    }
    return DeckLogFinish(parent,fd);
}

static int DeckLogMkdir(const char *path, mode_t mode) {
    DeckLogRequest request = DeckLogTarget(path);
    if (!request.level || request.level == 4) return deckLogMkdir(path,mode);
    int parent = DeckLogParent(request.level,true);
    if (parent < 0) return -1;
    return DeckLogFinish(parent,mkdirat(parent,request.leaf,mode & 0700));
}

static int DeckLogInfo(const char *path, struct stat *info, int (*fallback)(const char *, struct stat *)) {
    DeckLogRequest request = DeckLogTarget(path);
    if (!request.level) return fallback(path,info);
    int parent = DeckLogParent(request.level,false);
    if (parent < 0) return -1;
    int result = fstatat(parent,request.leaf,info,AT_SYMLINK_NOFOLLOW);
    if (!result && S_ISLNK(info->st_mode)) { errno = ELOOP; result = -1; }
    return DeckLogFinish(parent,result);
}

static int DeckLogStat(const char *path, struct stat *info) { return DeckLogInfo(path,info,deckLogStat); }
static int DeckLogLstat(const char *path, struct stat *info) { return DeckLogInfo(path,info,deckLogLstat); }
static int DeckLogAccess(const char *path,int mode) {
    DeckLogRequest request = DeckLogTarget(path);
    if (!request.level) return deckLogAccess(path,mode);
    int parent = DeckLogParent(request.level,false);
    if (parent < 0) return -1;
    return DeckLogFinish(parent,faccessat(parent,request.leaf,mode,AT_SYMLINK_NOFOLLOW));
}

// Each slot is filled by its original system binding before any game entry.
void *DeckModLogImport(const char *image, const char *name, void *original) {
    if (!deckLogImage[0] || !image || !name || !original ||
        strcmp(DeckLogNormalized(image),DeckLogNormalized(deckLogImage))) return original;
#define DECK_LOG_OP(api, suffix) if (!strcmp(name,#api)) { \
    if (deckLog##suffix && deckLog##suffix != original) return original; \
    deckLog##suffix = original; return (void *)DeckLog##suffix; }
    DECK_LOG_OP(mkdir, Mkdir)
    DECK_LOG_OP(open, Open)
    DECK_LOG_OP(stat, Stat)
    DECK_LOG_OP(lstat, Lstat)
    DECK_LOG_OP(access, Access)
#undef DECK_LOG_OP
    return original;
}
