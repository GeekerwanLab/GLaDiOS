// Test against the same cache implementation on macOS and in the isolated
// iOS lab. The fixture is a sparse synthetic file, never a real game asset.
#import "DeckPacks.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <unistd.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "check failed at line %d, errno %d\n", __LINE__, errno); return __LINE__; } } while (0)

#ifdef DECK_PACK_TESTING
static int permitted = -1;
uint64_t DeckPackTestSpace(uint64_t available) {
    if (permitted == 0) return (10ULL << 30) + (1 << 20) - 1;
    if (permitted > 0) permitted--;
    return available;
}
#endif

int CheckMacPacks(NSString *folder, NSString *scenario, FILE *log) {
    NSString *index = [folder stringByAppendingPathComponent:@"Index.json"];
    NSData *bytes = [NSData dataWithContentsOfFile:index];
    CHECK(bytes);
    NSArray *list = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:NULL];
    CHECK(list.count == 1);
    NSString *path = [folder stringByAppendingPathComponent:list[0][@"name"]];
    BOOL ok = DeckStartPacks(list, folder, folder, @"fixture", log);
    if ([scenario isEqualToString:@"existing"]) {
        CHECK(!ok);
        return 0;
    }
    CHECK(ok);
    ssize_t (*readAt)(int, void *, size_t, off_t) = DeckPackImport("pread");
    ssize_t (*sequential)(int, void *, size_t) = DeckPackImport("read");
    size_t (*buffered)(void *, size_t, size_t, FILE *) = DeckPackImport("fread");
    ssize_t (*scatter)(int, const struct iovec *, int) = DeckPackImport("readv");
    ssize_t (*scatterAt)(int, const struct iovec *, int, off_t) = DeckPackImport("preadv");
    CHECK(readAt && sequential && buffered && scatter && scatterAt && !DeckPackImport("write"));
    const off_t block = 1 << 20, large = 1LL << 32;
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    CHECK(fd >= 0);
    struct stat info;
    CHECK(!fstat(fd, &info) && info.st_size == large + 23 && info.st_blocks < 100000);
    uint8_t data[64] = {0};
#ifdef DECK_PACK_TESTING
    if ([scenario hasPrefix:@"low-"]) {
        permitted = [scenario isEqualToString:@"low-after"] ? 1 : 0;
        CHECK(readAt(fd, data, 8, 0) == -1 && errno == ENOSPC);
        CHECK(!DeckPackMap(fd, 0, 8, PROT_READ, MAP_PRIVATE) && errno == ENOSPC);
        CHECK(pread(fd, data, 8, 0) == 8 && !memcmp(data, (uint8_t[8]){0}, 8));
        close(fd);
        return 0;
    }
#endif
    if ([scenario isEqualToString:@"interrupt"]) {
        memset(data, '?', sizeof(data));
        CHECK(readAt(fd, data, 8, block - 3) == -1 && errno == EIO);
        CHECK(!memcmp(data, "????????", 8));
        CHECK(readAt(fd, data, 8, 0) == 8 && !memcmp(data, "AAAAAAAA", 8));
        CHECK(readAt(fd, data, 8, block) == -1 && errno == EIO);
        CHECK(pread(fd, data, 8, block) == 8 && !memcmp(data, (uint8_t[8]){0}, 8));
        close(fd);
        return 0;
    }
    if ([scenario isEqualToString:@"corrupt"] || [scenario isEqualToString:@"short"]) {
        CHECK(readAt(fd, data, 8, 0) == -1 && errno == EIO);
        CHECK(!DeckPackMap(fd, 0, 4096, PROT_READ, MAP_PRIVATE) && errno == EIO);
        CHECK(readAt(fd, data, 8, 0) == -1 && errno == EIO);
        close(fd);
        return 0;
    }
    CHECK(readAt(fd, data, 8, -1) == -1 && errno == EINVAL);
    CHECK(readAt(fd, data, 8, large + 23) == 0);
    CHECK(readAt(fd, data, 8, block - 3) == 8);
    CHECK(!memcmp(data, "AAABBBBB", 8) && lseek(fd, 0, SEEK_CUR) == 0);
    CHECK(lseek(fd, large - 4, SEEK_SET) == large - 4);
    CHECK(sequential(fd, data, sizeof(data)) == 27);
    CHECK(!memcmp(data, "DDDD", 4) && data[4] == 'E' && data[26] == 'E');
    struct iovec v[2] = {{data, 2}, {data + 12, 4}};
    CHECK(scatterAt(fd, v, 2, large - 2) == 6 && data[1] == 'D' && data[12] == 'E');
    CHECK(lseek(fd, block - 1, SEEK_SET) == block - 1);
    CHECK(scatter(fd, v, 2) == 6 && data[0] == 'A' && data[1] == 'B' && data[12] == 'B');
    CHECK(DeckPackMap(fd, 2 * block, 16384, PROT_READ, MAP_PRIVATE));
    void *mapped = mmap(NULL, 16384, PROT_READ, MAP_PRIVATE, fd, 2 * block);
    CHECK(mapped != MAP_FAILED && !memcmp(mapped, "CCCCCCCC", 8));
    CHECK(!munmap(mapped, 16384));
    CHECK(!DeckPackMap(fd, 0, 1, PROT_EXEC, MAP_PRIVATE) && errno == EACCES);
    CHECK(!DeckPackMap(fd, 0, 1, PROT_WRITE, MAP_SHARED) && errno == EACCES);
    close(fd);
    FILE *file = fopen(path.fileSystemRepresentation, "rb");
    CHECK(file);
    DeckPackStream(file);
    CHECK(!fseeko(file, large - 1, SEEK_SET) && buffered(data, 4, 8, file) == 6);
    CHECK(data[0] == 'D' && data[23] == 'E' && feof(file));
    fclose(file);
    fd = open(index.fileSystemRepresentation, O_RDONLY);
    CHECK(fd >= 0 && readAt(fd, data, 1, 0) == 1 && data[0] == '[');
    close(fd);
    return 0;
}

#if !TARGET_OS_IOS
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 3) return 2;
        return CheckMacPacks([NSString stringWithUTF8String:argv[1]], [NSString stringWithUTF8String:argv[2]], stderr);
    }
}
#endif
