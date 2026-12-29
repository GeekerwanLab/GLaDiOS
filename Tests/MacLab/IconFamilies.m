// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <AppKit/AppKit.h>
#include <assert.h>
#include "DeckICNS.inc"

static NSString *bundle;
static const char *AKGuestBundlePath(void) { return bundle.fileSystemRepresentation; }

// Only the pre-existing bitmap branch uses UIKit. Ensure ICNS never
// reaches that branch, even if the container is not decodable.
@interface UIImage : NSObject
@property CGImageRef CGImage;
@property CGSize size;
@end
@implementation UIImage
+ (instancetype)imageWithContentsOfFile:(NSString *)path { (void)path; abort(); }
@end
@interface IconFixture : NSImage @end
@implementation IconFixture
+ (NSImage *)imageNamed:(NSString *)name {
#include "IconResource.inc"
}
@end

static void word(NSMutableData *data, size_t index, uint32_t value) {
    uint32_t be = CFSwapInt32HostToBig(value);
    [data replaceBytesInRange:NSMakeRange(index, 4) withBytes:&be];
}

static NSMutableData *png(unsigned side) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, side, side, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    assert(ctx);
    CGContextSetRGBFillColor(ctx, .8, .4, .2, 1);
    CGContextFillRect(ctx, CGRectMake(0, 0, side, side));
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    NSMutableData *bytes = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)bytes, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(dest, image, NULL);
    assert(CGImageDestinationFinalize(dest));
    CFRelease(dest);
    CGImageRelease(image);
    return bytes;
}

static NSMutableData *family(void) {
    return [NSMutableData dataWithBytes:"icns\0\0\0\x08" length:8];
}
static void add(NSMutableData *data, const char *type, NSData *payload) {
    [data appendBytes:type length:4];
    [data increaseLengthBy:4];
    word(data, data.length-4, (uint32_t)payload.length+8);
    [data appendData:payload];
    word(data, 4, (uint32_t)data.length);
}
static void expect(NSData *data, size_t side, size_t logical) {
    CGSize points = CGSizeZero;
    CGImageRef result = DeckCreateIcon(data, &points);
    assert(result && CGImageGetWidth(result) == side && CGImageGetHeight(result) == side);
    assert(points.width == logical && points.height == logical);
    NSImage *original = [[NSImage alloc] initWithData:data];
    assert(original && CGSizeEqualToSize(points, original.size));
    CGImageRelease(result);
}
static void reject(NSData *data) {
    CGSize points = CGSizeMake(7, 5);
    assert(!DeckCreateIcon(data, &points));
    assert(points.width == 7 && points.height == 5);
}

int main(void) {
    @autoreleasepool {
        const struct { const char *type; size_t pixels, points; } cases[] = {
            {"ic07",128,128}, {"ic08",256,256}, {"ic09",512,512}, {"ic10",1024,512},
            {"ic11",32,16}, {"ic12",64,32}, {"ic13",256,128}, {"ic14",512,256}
        };
        NSMutableData *many = family();
        for (size_t i=0; i<sizeof cases/sizeof *cases; ++i) {
            NSMutableData *one = family();
            NSData *payload = png((unsigned)cases[i].pixels);
            add(one, cases[i].type, payload);
            expect(one, cases[i].pixels, cases[i].points);
            add(many, cases[i].type, payload);
        }
        expect(many, 1024, 512);
        NSData *payload = png(128);
        NSMutableData *one = family();
        add(one, "ic07", payload);
        reject(nil);
        reject(family());
        reject(payload);
        for (NSNumber *n in @[@0,@1,@7,@8,@15,@16,@(one.length-1)])
            reject([one subdataWithRange:NSMakeRange(0, n.unsignedIntegerValue)]);
        for (NSNumber *n in @[@0,@7,@8,@9,@(one.length),@(UINT32_MAX)]) {
            NSMutableData *broken = [one mutableCopy];
            word(broken, 12, n.unsignedIntValue);
            reject(broken);
        }
        NSMutableData *bad = [one mutableCopy];
        word(bad, 4, UINT32_MAX);
        reject(bad);
        bad = [one mutableCopy];
        word(bad, 0, 0);
        reject(bad);
        bad = [one mutableCopy];
        ((uint8_t *)bad.mutableBytes)[bad.length-1] ^= 1;
        reject(bad);
        add(bad, "ic11", png(32));
        reject(bad);
        bad = family();
        add(bad, "ic10", payload);
        reject(bad);
        bad = [one mutableCopy];
        add(bad, "ic07", payload);
        reject(bad);
        bad = [one mutableCopy];
        for (int i=0; i<64; ++i) add(bad, "test", [NSData data]);
        reject(bad);

        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [fm.currentDirectoryPath.stringByResolvingSymlinksInPath stringByAppendingString:@"/Example.app"];
        NSString *dir = [root stringByAppendingString:@"/Contents/Resources"];
        assert([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *leaf = @"Sample.icns", *file = [dir stringByAppendingPathComponent:leaf];
        assert([many writeToFile:file atomically:NO]);
        bundle = root;
        for (int i = 0; i < 2; ++i) {
            NSImage *image = [IconFixture imageNamed:leaf];
            assert(image && image.size.width == 512 && image.size.height == 512);
            if ([root hasPrefix:@"/var/"]) bundle = [@"/private" stringByAppendingString:root];
            else if ([root hasPrefix:@"/private/var/"]) bundle = [root substringFromIndex:8];
        }
        assert(![IconFixture imageNamed:@"Sample"] && ![IconFixture imageNamed:@"../Sample.icns"]);
        assert(![IconFixture imageNamed:@"Sample\0.icns"] && ![IconFixture imageNamed:file]);
        assert([payload writeToFile:file atomically:NO] && ![IconFixture imageNamed:leaf]);
        assert([one writeToFile:file atomically:NO]);
        NSString *other = [dir stringByAppendingString:@"/Link.icns"];
        assert(!symlink(file.fileSystemRepresentation,other.fileSystemRepresentation));
        assert(![IconFixture imageNamed:@"Link.icns"]);
        assert(!unlink(other.fileSystemRepresentation));
        assert(!link(file.fileSystemRepresentation,other.fileSystemRepresentation));
        assert(![IconFixture imageNamed:leaf] && ![IconFixture imageNamed:@"Link.icns"]);
        assert(!unlink(other.fileSystemRepresentation));
        assert(!truncate(file.fileSystemRepresentation, DeckIconLimit + 1));
        assert(!DeckIconData(bundle.fileSystemRepresentation, leaf));
        assert([one writeToFile:file atomically:NO]);
        NSString *prior = [root stringByAppendingString:@"/Actual"];
        assert(!rename(dir.fileSystemRepresentation,prior.fileSystemRepresentation));
        assert(!symlink(prior.fileSystemRepresentation, dir.fileSystemRepresentation));
        assert(![IconFixture imageNamed:leaf]);
        puts("PASS: real ICNS layers, desktop point sizes, integrity, bounded read and link refusal");
    }
}
