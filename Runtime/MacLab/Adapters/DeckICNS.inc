// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <ImageIO/ImageIO.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

enum { DeckIconLimit = 16 * 1024 * 1024, DeckIconMaxLayers = 16 };

static BOOL DeckIconSame(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino;
}

// Only one existing leaf. Verify the physical bundle, hold Resources open,
// and read the checked descriptor rather than reopening an absolute name.
static NSData *DeckIconData(const char *path, NSString *name) {
    char leaf[NAME_MAX + 1];
    if (!path || !name.length || [name containsString:@"\0"] ||
        ![name.pathExtension.lowercaseString isEqual:@"icns"] ||
        ![name getFileSystemRepresentation:leaf maxLength:sizeof leaf] || strpbrk(leaf, "/\\:")) return nil;
    NSString *root = [NSString stringWithUTF8String:path];
    if (![root hasPrefix:@"/"] || ![root.pathExtension.lowercaseString isEqual:@"app"] ||
        [root containsString:@"/../"] || [root containsString:@"/./"] || [root containsString:@"//"]) return nil;
    if ([root hasPrefix:@"/var/"]) root = [@"/private" stringByAppendingString:root];
    int flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC;
    int app = open(root.fileSystemRepresentation, flags);
    if (app < 0) return nil;
    int dir = -1, fd = -1, check = -1;
    @try {
        struct stat bundle, folder, file, current;
        if (fstat(app, &bundle) || lstat(path, &current) || !DeckIconSame(&bundle, &current)) return nil;
        dir = openat(app, "Contents/Resources", flags);
        if (dir < 0 || fstat(dir, &folder) || folder.st_dev != bundle.st_dev ||
            fstatat(dir, leaf, &file, AT_SYMLINK_NOFOLLOW) || file.st_dev != folder.st_dev ||
            !S_ISREG(file.st_mode) || file.st_nlink != 1 || file.st_size < 16 || file.st_size > DeckIconLimit) return nil;
        fd = openat(dir, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
        if (fd < 0 || fstat(fd, &current) || !DeckIconSame(&file, &current)) return nil;
        NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)file.st_size];
        for (size_t offset = 0; offset < data.length;) {
            ssize_t n = read(fd, (char *)data.mutableBytes + offset, data.length - offset);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) return nil;
            offset += (size_t)n;
        }
        if (fstatat(dir, leaf, &current, AT_SYMLINK_NOFOLLOW) || !DeckIconSame(&file, &current) ||
            current.st_nlink != 1 || current.st_size != file.st_size ||
            current.st_ctimespec.tv_sec != file.st_ctimespec.tv_sec ||
            current.st_ctimespec.tv_nsec != file.st_ctimespec.tv_nsec) return nil;
        check = open([root stringByAppendingString:@"/Contents/Resources"].fileSystemRepresentation, flags);
        if (check < 0 || fstat(check, &current) || !DeckIconSame(&folder, &current) ||
            lstat(path, &current) || !DeckIconSame(&bundle, &current)) return nil;
        return data;
    } @finally {
        if (check >= 0) close(check);
        if (fd >= 0) close(fd);
        if (dir >= 0) close(dir);
        close(app);
    }
}

static uint32_t DeckIconWord(const uint8_t *p) {
    uint32_t word;
    memcpy(&word, p, sizeof word);
    return CFSwapInt32BigToHost(word);
}

// ImageIO may tolerate truncated PNGs. Check the chunk boundaries and CRCs
// before asking the system ICNS reader to decode the original container.
static BOOL DeckIconPNG(const uint8_t *p, size_t size, unsigned side) {
    if (size < 45 || memcmp(p, "\x89PNG\r\n\x1a\n", 8)) return NO;
    BOOL pixels = NO;
    for (size_t offset = 8, chunks = 0; size - offset >= 12 && chunks < 4096; ++chunks) {
        uint32_t length = DeckIconWord(p + offset);
        const uint8_t *tag = p + offset + 4;
        if (length > size - offset - 12 || crc32(0, tag, length + 4) != DeckIconWord(tag + 4 + length)) return NO;
        if (!chunks) {
            if (memcmp(tag, "IHDR", 4) || length != 13 || DeckIconWord(tag+4) != side ||
                DeckIconWord(tag+8) != side) return NO;
        } else if (!memcmp(tag, "IHDR", 4) || !memcmp(tag, "acTL", 4)) return NO;
        if (!memcmp(tag, "IDAT", 4) && length) pixels = YES;
        offset += length + 12;
        if (!memcmp(tag, "IEND", 4)) return pixels && !length && offset == size;
    }
    return NO;
}

typedef struct { char type[5]; unsigned side, dpi; } DeckIconLayer;
static const DeckIconLayer deckIconLayers[] = {
    {"ic04",16,72}, {"ic05",32,72}, {"ic06",48,72},
    {"icp4",16,72}, {"icp5",32,72}, {"icp6",64,72},
    {"ic07",128,72}, {"ic08",256,72}, {"ic09",512,72}, {"ic10",1024,144},
    {"ic11",32,144}, {"ic12",64,144}, {"ic13",256,144}, {"ic14",512,144}
};

static CGImageRef DeckCreateIcon(NSData *data, CGSize *points) CF_RETURNS_RETAINED;
static CGImageRef DeckCreateIcon(NSData *data, CGSize *points) {
    const uint8_t *p = data.bytes;
    size_t size = data.length, count = 0, records = 0;
    if (size < 16 || size > DeckIconLimit || memcmp(p, "icns", 4) || DeckIconWord(p + 4) != size) return NULL;
    unsigned mask = 0;
    for (size_t off = 8; off < size;) {
        if (++records > 64 || size - off < 8) return NULL;
        uint32_t length = DeckIconWord(p + off + 4);
        if (length < 8 || length > size - off) return NULL;
        for (size_t i = 0; i < sizeof deckIconLayers / sizeof *deckIconLayers; ++i) {
            if (memcmp(p + off, deckIconLayers[i].type, 4)) continue;
            if ((mask & (1u << i)) || ++count > DeckIconMaxLayers || length <= 8) return NULL;
            mask |= 1u << i;
            if (length >= 16 && !memcmp(p + off + 8, "\x89PNG", 4) &&
                !DeckIconPNG(p + off + 8, length - 8, deckIconLayers[i].side)) return NULL;
            break;
        }
        off += length;
    }
    if (!count) return NULL;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return NULL;
    CGImageRef best = NULL;
    unsigned bestSide = 0, bestDPI = 0;
    CFStringRef type = CGImageSourceGetType(source);
    if (!type || !CFEqual(type, CFSTR("com.apple.icns")) || CGImageSourceGetCount(source) != count ||
        CGImageSourceGetStatus(source) != kCGImageStatusComplete) goto done;
    for (size_t index = 0; index < count; ++index) {
        NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, index, NULL));
        double width = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
        double height = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
        double dpi = [info[(__bridge NSString *)kCGImagePropertyDPIWidth] doubleValue];
        double vertical = [info[(__bridge NSString *)kCGImagePropertyDPIHeight] doubleValue];
        if (width != height || dpi != vertical) goto invalid;
        unsigned match = 0;
        for (size_t i = 0; i < sizeof deckIconLayers / sizeof *deckIconLayers; ++i)
            if ((mask & (1u << i)) && deckIconLayers[i].side == width && deckIconLayers[i].dpi == dpi) {
                match = 1u << i;
                break;
            }
        if (!match) goto invalid;
        mask &= ~match;
        NSDictionary *options = @{(__bridge id)kCGImageSourceShouldCacheImmediately:@YES};
        CGImageRef image = CGImageSourceCreateImageAtIndex(source, index, (__bridge CFDictionaryRef)options);
        if (!image || CGImageGetWidth(image) != width || CGImageGetHeight(image) != height ||
            CGImageSourceGetStatusAtIndex(source, index) != kCGImageStatusComplete) {
            if (image) CGImageRelease(image);
            goto invalid;
        }
        if (width > bestSide || (width == bestSide && dpi > bestDPI)) {
            if (best) CGImageRelease(best);
            best = image;
            bestSide = (unsigned)width;
            bestDPI = (unsigned)dpi;
        } else CGImageRelease(image);
    }
    *points = CGSizeMake(bestSide * 72 / bestDPI, bestSide * 72 / bestDPI);
    goto done;
invalid:
    if (best) CGImageRelease(best);
    best = NULL;
done:
    CFRelease(source);
    return best;
}
