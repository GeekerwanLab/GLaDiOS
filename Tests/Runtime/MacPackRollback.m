// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/* Standalone macOS test. Every list ends with a locally rejected name.
   T=$(mktemp -d) && \
   xcrun clang -fobjc-arc -Wall -Werror -IRuntime/MacLab -framework Foundation -framework Security \
       Runtime/MacLab/DeckPacks.m Tests/Runtime/MacPackRollback.m -o "$T/rollback" && "$T/rollback"
 */
#import "DeckPacks.h"
#include <fcntl.h>
#include <unistd.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "line %d: %s\n", __LINE__, #test); return 1; } } while (0)

static NSString *const directory = @"Baldur's Gate 3.app/Contents/Data";

static NSDictionary *record(NSString *name) {
    NSString *hash = [[NSMutableData dataWithLength:32] base64EncodedStringWithOptions:0];
    return @{@"name": [directory stringByAppendingPathComponent:name], @"size": @8, @"hashes": hash};
}

static int openDescriptors(void) {
    int total = 0;
    for (int fd = 0; fd < 1024; fd++) {
        if (fcntl(fd, F_GETFD) != -1) total++;
    }
    return total;
}

static int attempt(NSString *root, NSArray *entries, const char *failure) {
    NSArray *records = [entries arrayByAddingObject:record(@"Next.txt")];
    char output[512] = {0};
    FILE *log = fmemopen(output, sizeof(output), "w");
    CHECK(log);
    int before = openDescriptors();
    BOOL started = DeckStartPacks(records, root, root, @"fixture", log);
    fclose(log);
    CHECK(!started);
    CHECK(!DeckPackImport("read") && !DeckPackImport("pread") && !DeckPackImport("fread"));
    CHECK(!DeckPackImport("readv") && !DeckPackImport("preadv"));
    CHECK(openDescriptors() == before);

    // A stale session guard would also return NO, without reaching this record.
    CHECK(strstr(output, failure));
    return 0;
}

static int run(NSString *root) {
    NSString *folder = [root stringByAppendingPathComponent:directory];
    CHECK([NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES
                                                  attributes:nil error:NULL]);
    NSDictionary *first = record(@"First.pak");
    CHECK(attempt(root, @[first], "cache setup failed for Next.txt") == 0);

    // Reuse the marked cache, preserving even bytes beyond the requested size.
    NSString *cache = [folder stringByAppendingPathComponent:@"First.pak"];
    NSData *original = [@"original cache" dataUsingEncoding:NSUTF8StringEncoding];
    int fd = open(cache.fileSystemRepresentation, O_WRONLY);
    CHECK(fd >= 0 && write(fd, original.bytes, original.length) == (ssize_t)original.length);
    close(fd);
    NSArray *pair = @[first, record(@"Second.pak")];
    for (int i = 0; i < 3; i++) {
        CHECK(attempt(root, pair, "cache setup failed for Next.txt") == 0);
        CHECK([[NSData dataWithContentsOfFile:cache] isEqualToData:original]);
    }

    NSString *unmarked = [folder stringByAppendingPathComponent:@"Original.pak"];
    CHECK([original writeToFile:unmarked atomically:YES]);
    CHECK(attempt(root, [pair arrayByAddingObject:record(@"Original.pak")],
                  "cache setup failed for Original.pak") == 0);
    CHECK([[NSData dataWithContentsOfFile:unmarked] isEqualToData:original]);
    CHECK([[NSData dataWithContentsOfFile:cache] isEqualToData:original]);
    return 0;
}

int main(void) {
    @autoreleasepool {
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        int result = run(root);
        CHECK([NSFileManager.defaultManager removeItemAtPath:root error:NULL]);
        return result;
    }
}
