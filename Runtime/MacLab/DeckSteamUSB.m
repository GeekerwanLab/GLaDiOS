// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Development builds only. A single USB-mux stream to the paired Mac that
// prepared this launch. No interface on the LAN, no persistent preference.
#import <Foundation/Foundation.h>
#import "DeckLaunchEvent.h"
#import <CommonCrypto/CommonHMAC.h>
#import <CommonCrypto/CommonDigest.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <unistd.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>

#if !GLADIOS_MAC_STEAM_USB
#error Explicit development build required
#endif

enum { DeckUSBVersion = 1, DeckUSBMaxData = 4096, DeckUSBRefs = 128 };
typedef struct {
    uint32_t version, app, port, expires;
    uint8_t digest[32], key[32];
} DeckUSBPlan;
typedef struct {
    uint64_t arg[4], result;
    uint32_t length;
    uint8_t data[DeckUSBMaxData];
} DeckUSBPacket;
typedef struct {
    uint32_t op, size;
    uint64_t args[4];
} DeckUSBRequest;
typedef struct {
    uint32_t op, size;
    uint64_t result;
} DeckUSBReply;
_Static_assert(sizeof(DeckUSBPlan) == 80 && sizeof(DeckUSBRequest) == 40 &&
               sizeof(DeckUSBReply) == 16, "USB wire layout");
_Static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__, "USB lab requires little endian");

static pthread_mutex_t deckUSBLock = PTHREAD_MUTEX_INITIALIZER;
static int deckUSBStream = -1;
static NSString *deckUSBImage;
static bool deckOxygenMenu;
static uint8_t deckUSBTokens[DeckUSBRefs];

// The SDK objects stay on the Mac. Only tokens issued by that session may
// be passed back. No received token is ever dereferenced as an address.
static uint64_t DeckUSBHandle(void *pointer) {
    uintptr_t p = (uintptr_t)pointer, first = (uintptr_t)&deckUSBTokens[0];
    return p > first && p - first < DeckUSBRefs ? p - first : 0;
}
static void *DeckUSBPointer(uint64_t index) {
    return index > 0 && index < DeckUSBRefs ? &deckUSBTokens[index] : NULL;
}
static void DeckUSBString(DeckUSBPacket *p, const char *value) {
    if (!value || p->length >= DeckUSBMaxData) {
        p->length = UINT32_MAX;
        return;
    }
    size_t left = DeckUSBMaxData - p->length;
    size_t n = strnlen(value, left);
    if (n >= left) {
        p->length = UINT32_MAX;
        return;
    }
    memcpy(p->data + p->length, value, n + 1);
    p->length += (uint32_t)n + 1;
}

// The original C API returns pointers valid across calls. Keep a bounded,
// immutable collection through teardown, including for concurrent readers.
static const char *DeckUSBCString(const DeckUSBPacket *p) {
    if (!p->length || p->length > DeckUSBMaxData || p->data[p->length - 1]) return NULL;
    static NSMutableSet<NSData *> *strings;
    @autoreleasepool {
        NSData *data = [NSData dataWithBytes:p->data length:p->length];
        pthread_mutex_lock(&deckUSBLock);
        if (!strings) strings = [NSMutableSet set];
        NSData *existing = [strings member:data];
        if (!existing && strings.count < 1024) {
            [strings addObject:data];
            existing = data;
        }
        const char *result = existing.bytes;
        pthread_mutex_unlock(&deckUSBLock);
        return result;
    }
}

static bool DeckUSBTransfer(int fd, void *data, size_t length, bool writing) {
    uint8_t *cursor = data;
    while (length) {
        ssize_t n = writing ? send(fd, cursor, length, 0) : recv(fd, cursor, length, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        length -= (size_t)n;
        cursor += n;
    }
    return true;
}

static void DeckUSBDisconnect(void) {
    if (deckUSBStream >= 0) close(deckUSBStream);
    deckUSBStream = -1;
}

static bool DeckUSBInvoke(uint32_t op, DeckUSBPacket *packet) {
    DeckUSBRequest request = { .op = op, .size = packet->length };
    memcpy(request.args, packet->arg, sizeof(request.args));
    DeckUSBReply response = {0};
    pthread_mutex_lock(&deckUSBLock);
    int fd = deckUSBStream;
    bool ok = fd >= 0 && request.size <= DeckUSBMaxData &&
        DeckUSBTransfer(fd, &request, sizeof request, true) &&
        DeckUSBTransfer(fd, packet->data, request.size, true) &&
        DeckUSBTransfer(fd, &response, sizeof response, false) &&
        response.op == op && response.size <= DeckUSBMaxData &&
        DeckUSBTransfer(fd, packet->data, response.size, false);
    if (!ok) DeckUSBDisconnect();
    pthread_mutex_unlock(&deckUSBLock);
    packet->result = ok ? response.result : 0;
    packet->length = ok ? response.size : 0;
    if (!ok) errno = ENOTCONN;
    return ok;
}

#include "DeckSteamExports.inc"

static bool DeckUSBHandshake(int fd, const DeckUSBPlan *plan) {
    int yes = 1;
    struct timeval limit = { .tv_sec = 8 };
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes) ||
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit) ||
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit) ||
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes)) return false;
    // A fresh nonce binds both directions to the launch and the typed
    // dispatch table. Neither end sends the ticket or a sign-in credential.
    uint8_t hello[64], transcript[112], proof[32], expected[32];
    arc4random_buf(hello, 32);
    memcpy(transcript, plan, 48);
    memcpy(transcript + 48, deckUSBABI, 32);
    memcpy(transcript + 80, hello, 32);
    CCHmac(kCCHmacAlgSHA256, plan->key, 32, transcript, sizeof transcript, hello + 32);
    CCHmac(kCCHmacAlgSHA256, plan->key, 32, hello, sizeof hello, expected);
    return DeckUSBTransfer(fd, hello, sizeof hello, true) &&
           DeckUSBTransfer(fd, proof, sizeof proof, false) &&
           !timingsafe_bcmp(proof, expected, sizeof proof);
}

static int DeckUSBAccept(const DeckUSBPlan *plan) {
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    if (listener < 0) return -1;
    int fd = -1;
    struct sockaddr_in local = {.sin_len = sizeof(local), .sin_family = AF_INET,
                                 .sin_port = htons((uint16_t)plan->port),
                                 .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    struct pollfd wait = {.fd = listener, .events = POLLIN};
    if (!bind(listener, (const struct sockaddr *)&local, sizeof local) && !listen(listener, 1) &&
        poll(&wait, 1, 6000) > 0 && (wait.revents & POLLIN))
        fd = accept(listener, NULL, NULL);
    close(listener);
    if (fd < 0) return -1;
    if (!DeckUSBHandshake(fd, plan)) {
        close(fd);
        return -1;
    }
    return fd;
}

static bool DeckUSBMatch(const DeckUSBPlan *plan, uint32_t app, NSDictionary *hashes, NSString **match) {
    const char *known = DeckUSBExpected(app);
    time_t now = time(NULL);
    if (!known || app == 48000 || now <= 0 || plan->version != DeckUSBVersion || plan->app != app ||
        plan->expires < now || plan->expires > now + 240 ||
        plan->port < 49152 || plan->port > 65535) return false;
    char hex[65];
    for (int i = 0; i < 32; ++i) snprintf(hex + 2*i, 3, "%02x", plan->digest[i]);
    if (strcmp(known, hex)) return false;
    NSString *image = nil;
    for (NSString *name in hashes) {
        if (![name.lastPathComponent isEqual:@"libsteam_api.dylib"]) continue;
        if (image || ![hashes[name] isEqual:@(hex)]) return false;
        image = name;
    }
    if (!image) return false;
    *match = image;
    return true;
}

// Use the same advisory lock as the paired AFC writer. Drop it before
// accepting a socket. An ordinary launch without a plan creates no file.
static int DeckUSBConsume(uint32_t app, DeckUSBPlan *plan) {
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/GLaDiOS-Mac-USB.plan"];
    const char *name = path.fileSystemRepresentation;
    struct stat before, after;
    if (lstat(name, &before)) return errno == ENOENT ? 0 : -1;
    if (!S_ISREG(before.st_mode) || before.st_nlink != 1 || before.st_size != sizeof *plan) return -1;
    NSString *lock = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/GLaDiOS-Mac-USB.lock"];
    int guard = open(lock.fileSystemRepresentation, O_RDWR | O_NOFOLLOW | O_CREAT | O_NONBLOCK | O_CLOEXEC, 0600);
    if (guard < 0) return -1;
    int result = -1;
    struct stat guardInfo;
    if (!fstat(guard, &guardInfo) && S_ISREG(guardInfo.st_mode) && guardInfo.st_nlink == 1 &&
        !guardInfo.st_size && !flock(guard, LOCK_EX | LOCK_NB)) {
        int fd = open(name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (fd >= 0) {
            struct stat seen;
            if (!fstat(fd, &seen) && S_ISREG(seen.st_mode) && seen.st_nlink == 1 &&
                seen.st_size == sizeof *plan && seen.st_dev == before.st_dev && seen.st_ino == before.st_ino &&
                read(fd, plan, sizeof *plan) == sizeof *plan && !lstat(name, &after) &&
                seen.st_dev == after.st_dev && seen.st_ino == after.st_ino && plan->version == DeckUSBVersion) {
                if (plan->app != app) result = 0;
                else if (!unlink(name)) result = 1;
            }
            close(fd);
        }
    }
    close(guard);
    return result;
}

bool DeckUSBBegin(uint32_t app, NSDictionary *verified) {
    if (!DeckUSBExpected(app)) return true;
    DeckUSBPlan plan = {0};
    int claim = DeckUSBConsume(app, &plan);
    if (claim <= 0) {
        memset_s(&plan, sizeof plan, 0, sizeof plan);
        return claim == 0;
    }
    bool expired = plan.expires < time(NULL);
    NSString *match = nil;
    if (DeckUSBMatch(&plan, app, verified, &match)) {
        deckUSBStream = DeckUSBAccept(&plan);
        if (deckUSBStream >= 0) {
            deckOxygenMenu = app == 457140;
            deckUSBImage = [match copy];
            DeckObserveService(DeckServiceMenuTest, 1);
        }
    }
    memset_s(&plan, sizeof plan, 0, sizeof plan);
    return expired || deckUSBImage != nil;
}

// A menu check has no permission to issue, accept, or forward credentials.
// SteamUser021 documents handle zero as issuance failure, while result
// zero for BeginAuthSession would mean *success*. Never read a caller's
// buffer. Disabled functionality must not look like a missing native DLL.
// All initialization, subscription and DLC checks remain with the SDK.
static uint32_t DeckDeclineIssuance(void *user, void *out, int32_t capacity, uint32_t *size) {
    (void)user; (void)out; (void)capacity;
    if (size) *size = 0;
    return 0;
}

static int32_t DeckDeclineValidation(void *user, const void *bytes, int32_t size, uint64_t identity) {
    (void)user; (void)bytes; (void)size; (void)identity;
    return 1; // k_EBeginAuthSessionResultInvalidTicket
}

// There is no session to end and no ticket to cancel in restricted mode.
// Do not send a handle or identity to another process.
static void DeckCloseDeniedSession(void *user, uint64_t identity) { (void)user; (void)identity; }
static void DeckCloseDeniedTicket(void *user, uint32_t handle) { (void)user; (void)handle; }

void *DeckUSBResolve(const char *path, const char *name, void *original) {
    if (!original || !deckUSBImage || !path || !name ||
        strcmp(path, deckUSBImage.fileSystemRepresentation)) return original;
    if (strncmp(name, "SteamAPI_", 9) && strncmp(name, "SteamInternal_", 14)) return original;
    if (deckOxygenMenu) {
        if (!strcmp(name, "SteamAPI_ISteamUser_GetAuthSessionTicket")) return DeckDeclineIssuance;
        if (!strcmp(name, "SteamAPI_ISteamUser_BeginAuthSession")) return DeckDeclineValidation;
        if (!strcmp(name, "SteamAPI_ISteamUser_EndAuthSession")) return DeckCloseDeniedSession;
        if (!strcmp(name, "SteamAPI_ISteamUser_CancelAuthTicket")) return DeckCloseDeniedTicket;
    } else if (!strcmp(name, "SteamAPI_ISteamUser_UserHasLicenseForApp") ||
               !strcmp(name, "SteamAPI_ISteamInput_ActivateActionSet")) {
        return NULL;
    }
    void *remote = DeckUSBExport(name);
    if (remote) return remote;
    // Report only an exported method name to the paired host, never values.
    // In particular an unsupported call cannot consume an opaque remote
    // interface as a pointer inside the local SDK.
    if (strnlen(name, 128) < 128) {
        DeckUSBPacket packet = {0};
        DeckUSBString(&packet, name);
        DeckUSBInvoke(0, &packet);
    }
    return NULL;
}

void DeckUSBFinish(void) {
    pthread_mutex_lock(&deckUSBLock);
    DeckUSBDisconnect();
    pthread_mutex_unlock(&deckUSBLock);
}
