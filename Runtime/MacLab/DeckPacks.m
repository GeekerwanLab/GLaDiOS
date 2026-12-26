// A local sparse cache for immutable game archives. No code, libraries,
// save files, or arbitrary paths are addressable over the USB connection.
#import "DeckPacks.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <sys/xattr.h>
#include <unistd.h>

enum { Block = 1 << 20, MaxPacks = 128, Digest = CC_SHA256_DIGEST_LENGTH };
typedef struct {
    int backing;
    dev_t device;
    ino_t inode;
    off_t size;
    const uint8_t *hashes;
    uint8_t *present;
} Pack;
static Pack packs[MaxPacks];
static size_t count;
static NSMutableArray<NSData *> *digests;
static pthread_mutex_t ioLock = PTHREAD_MUTEX_INITIALIZER;
// All reads in the separate lab travel through one ordered USB stream.
static pthread_mutex_t *const rangeLock = &ioLock;
static dispatch_group_t connecting;
static int transport = -1;
static FILE *events;
static uint8_t *buffer;
static uint64_t transferred;
static const char marker[] = "com.geekerwanlab.iDeck.temporary-pack";

static pthread_mutex_t *cursorLock(Pack *pack) {
    (void)pack;
    return &ioLock;
}

static bool copyBytes(int fd, void *ptr, size_t size, bool output) {
    uint8_t *p = ptr;
    while (size) {
        ssize_t n = output ? send(fd, p, size, 0) : recv(fd, p, size, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        p += n;
        size -= n;
    }
    return true;
}

static int listenLocally(uint16_t *port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_in addr = {.sin_len = sizeof(addr), .sin_family = AF_INET,
                               .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t length = sizeof(addr);
    if (bind(fd, (struct sockaddr *)&addr, length) || getsockname(fd, (struct sockaddr *)&addr, &length) ||
        listen(fd, 1) || ntohs(addr.sin_port) < 1024) {
        close(fd);
        return -1;
    }
    *port = ntohs(addr.sin_port);
    return fd;
}

static int acceptOne(int server, NSData *ticket) {
    struct pollfd p = {.fd = server, .events = POLLIN};
    int fd = poll(&p, 1, 300000) > 0 ? accept(server, NULL, NULL) : -1;
    close(server);
    if (fd < 0) return -1;
    int yes = 1;
    struct timeval limit = {.tv_sec = 30};
    uint8_t answer[32];
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) ||
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit)) ||
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof(limit)) ||
        !copyBytes(fd, (void *)ticket.bytes, 32, true) || !copyBytes(fd, answer, 32, false) ||
        timingsafe_bcmp(answer, (const uint8_t *)ticket.bytes + 32, 32)) {
        close(fd);
        return -1;
    }
    return fd;
}

static bool prepareFile(NSString *root, NSDictionary *record, bool resize[]) {
    NSString *name = record[@"name"];
    NSString *prefix = @"Baldur's Gate 3.app/Contents/Data/";
    if (![name hasPrefix:prefix] || ![name.pathExtension isEqualToString:@"pak"] ||
        [name.pathComponents containsObject:@".."]) return false;
    NSString *dir = name.stringByDeletingLastPathComponent;
    if (![dir isEqualToString:[prefix substringToIndex:prefix.length - 1]] &&
        ![dir isEqualToString:[prefix stringByAppendingString:@"Localization"]]) return false;
    NSString *path = [root stringByAppendingPathComponent:name];
    if (![path.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath
            isEqualToString:path.stringByDeletingLastPathComponent]) return false;
    off_t size = [record[@"size"] longLongValue];
    if (size <= 0 || size > (1LL << 40)) return false;
    size_t n = (size + Block - 1) / Block;
    NSData *hash = [[NSData alloc] initWithBase64EncodedString:record[@"hashes"] options:0];
    if (hash.length != Digest * n) return false;

    // Never truncate or reuse a real game file. Reopen only our own cache
    // and recheck each previously stored block on its first access this run.
    const char *file = path.fileSystemRepresentation;
    int fd = open(file, O_RDWR | O_NOFOLLOW | O_CREAT | O_EXCL, 0600);
    bool fresh = fd >= 0;
    if (!fresh && errno == EEXIST) fd = open(file, O_RDWR | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return false;
    struct stat info;
    char tag = 0;
    if (fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_nlink != 1 ||
        (fresh && fsetxattr(fd, marker, "1", 1, 0, XATTR_CREATE)) ||
        fgetxattr(fd, marker, &tag, 1, 0, 0) != 1 || tag != '1' ||
        (fresh && ftruncate(fd, size))) {
        close(fd);
        if (fresh) unlink(file);
        return false;
    }
    uint8_t *present = calloc(n, 1);
    if (!present) {
        close(fd);
        return false;
    }
    size_t index = digests.count;
    [digests addObject:hash];
    packs[index] = (Pack){fd, info.st_dev, info.st_ino, size, hash.bytes, present};
    resize[index] = !fresh && info.st_size != size;
    fprintf(events, "[packs] %zu %s %lld bytes\n", index, name.lastPathComponent.UTF8String, size);
    return true;
}

// digests tracks prepared slots. Only count exposes them to guest reads.
// Once published, the files must stay open for the guest's lifetime.
static BOOL failPackSetup(NSDictionary *record) {
    int saved = errno;
    if (record) fprintf(events, "[packs] cache setup failed for %s errno=%d\n",
                        [record[@"name"] lastPathComponent].UTF8String, saved);
    for (size_t i = 0, n = digests.count; i < n; i++) {
        close(packs[i].backing);
        free(packs[i].present);
        packs[i] = (Pack){0};
    }
    digests = nil;
    free(buffer);
    buffer = NULL;
    events = NULL;
    errno = saved;
    return NO;
}

BOOL DeckStartPacks(NSArray *records, NSString *root, NSString *documents, NSString *source, FILE *log) {
    if (count || digests || !records.count || records.count > MaxPacks || !source.length || !log) return NO;
    root = root.stringByResolvingSymlinksInPath;
    events = log;
    digests = [NSMutableArray new];
    if (!digests) return failPackSetup(nil);
    bool resize[MaxPacks];
    for (NSDictionary *record in records) {
        if (!prepareFile(root, record, resize)) return failPackSetup(record);
    }
    buffer = malloc(Block);
    if (!buffer) return failPackSetup(nil);

    // Don't truncate a reusable cache if a later record fails validation.
    size_t prepared = digests.count;
    for (size_t i = 0; i < prepared; i++) {
        if (resize[i] && ftruncate(packs[i].backing, packs[i].size)) return failPackSetup(records[i]);
    }

    uint8_t randomBytes[64];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(randomBytes), randomBytes)) return failPackSetup(nil);
    NSData *ticket = [NSData dataWithBytes:randomBytes length:sizeof(randomBytes)];
    NSMutableString *hex = [NSMutableString new];
    for (size_t i = 0; i < sizeof(randomBytes); i++) [hex appendFormat:@"%02x", randomBytes[i]];
    uint16_t port;
    int fd = listenLocally(&port);
    if (fd < 0) return failPackSetup(nil);
    NSDictionary *session = @{@"port": @(port), @"ticket": hex, @"source": source, @"pid": @(getpid())};
    NSData *data = [NSJSONSerialization dataWithJSONObject:session options:0 error:NULL];
    NSString *path = [documents stringByAppendingPathComponent:@"PackSession.json"];
    if (![data writeToFile:path atomically:YES]) {
        close(fd);
        return failPackSetup(nil);
    }
    connecting = dispatch_group_create();
    dispatch_group_async(connecting, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        transport = acceptOne(fd, ticket);
        unlink(path.fileSystemRepresentation);
        fprintf(events, "[packs] USB %s\n", transport < 0 ? "unavailable" : "ready");
    });
    count = prepared;
    return YES;
}

static bool matches(Pack *pack, size_t number, size_t length) {
    uint8_t hash[Digest];
    CC_SHA256(buffer, (CC_LONG)length, hash);
    return !memcmp(hash, pack->hashes + number * Digest, Digest);
}

static int checkSpace(int fd, size_t length) {
    struct statfs fs;
    if (fstatfs(fd, &fs)) return errno;
    uint64_t available = (uint64_t)fs.f_bavail * fs.f_bsize;
#ifdef DECK_PACK_TESTING
    extern uint64_t DeckPackTestSpace(uint64_t);
    available = DeckPackTestSpace(available);
#endif
    return available < (10ULL << 30) + length ? ENOSPC : 0;
}

static int fetch(Pack *pack, size_t number) {
    if (pack->present[number]) return 0;
    off_t offset = (off_t)number * Block;
    size_t length = (size_t)MIN((off_t)Block, pack->size - offset);
    int fd = pack->backing;
    if (pread(fd, buffer, length, offset) != (ssize_t)length || !matches(pack, number, length)) {
        int error = checkSpace(fd, length);
        if (error) return error;
        if (dispatch_group_wait(connecting, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC)) ||
            transport < 0) return EIO;
        uint32_t request[2] = {htonl((uint32_t)(pack - packs)), htonl((uint32_t)number)};
        if (!copyBytes(transport, request, sizeof(request), true) ||
            !copyBytes(transport, buffer, length, false) || !matches(pack, number, length)) {
            close(transport);
            transport = -1;
            return EIO;
        }
        // USB may have stalled while other processes consumed free space.
        // A partial write is never advertised as a complete cached block.
        size_t written = 0;
        while (written < length) {
            error = checkSpace(fd, length - written);
            if (error) return error;
            ssize_t n = pwrite(fd, buffer + written, length - written, offset + written);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) return n ? errno : EIO;
            written += n;
        }
        transferred += length;
        if (transferred <= 8 * Block || (transferred % (64 * Block)) < length)
            fprintf(events, "[packs] block ok file=%td number=%zu transferred=%llu\n",
                    pack - packs, number, transferred);
    }
    pack->present[number] = 1;
    return 0;
}

static bool ready(Pack *pack, off_t pos, size_t length) {
    if (pos < 0) {
        errno = EINVAL;
        return false;
    }
    if (!length || pos >= pack->size) return true;
    size_t last = (pos + MIN(length, (size_t)(pack->size - pos)) - 1) / Block;
    for (size_t number = pos / Block; number <= last; number++) {
        int error = fetch(pack, number);
        if (error) {
            fprintf(events, "[packs] read failed file=%td number=%zu errno=%d\n", pack - packs, number, error);
            errno = error;
            return false;
        }
    }
    return true;
}

#include "DeckPackIO.inc"

void DeckFinishPacks(void) {
    if (!connecting) return;
    // The guest can return before the Mac debugger has detached. Complete
    // the one-shot handshake, then close the data link even in that case.
    dispatch_group_notify(connecting, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        pthread_mutex_lock(&ioLock);
        if (transport >= 0) {
            close(transport);
            transport = -1;
        }
        fprintf(events, "[packs] session complete, received %llu bytes\n", transferred);
        pthread_mutex_unlock(&ioLock);
    });
}
