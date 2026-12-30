// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Exercise the prepared adapter's actual Images.m without loading macOS AppKit.
#import "Images.h"
#include "DeckBitmap.inc"
#include <assert.h>

@implementation AKStubObject
@end
void AKLog(NSString *format, ...) { (void)format; }
void AKCursorHide(void) {}
void AKCursorUnhide(void) {}

static NSBitmapImageRep *bitmap(NSInteger width, NSInteger height, BOOL alpha, NSUInteger format, NSInteger stride) {
    return [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width pixelsHigh:height
        bitsPerSample:8 samplesPerPixel:alpha ? 4 : 3 hasAlpha:alpha isPlanar:NO colorSpaceName:@"NSDeviceRGBColorSpace"
        bitmapFormat:format bytesPerRow:stride bitsPerPixel:0];
}

static NSImage *container(NSBitmapImageRep *rep) {
    NSImage *image = [[NSImage alloc] initWithSize:CGSizeMake(1.5, 1)];
    [image addRepresentation:[NSImageRep new]];
    [image addRepresentation:rep];
    return image;
}

static const unsigned char rgba[] = {
    255, 0, 0, 255,  0, 128, 0, 128,  0, 0, 0, 0,
    0, 0, 255, 255,  0, 0, 0, 255,  255, 255, 255, 255
};

static void check(NSBitmapImageRep *rep) {
    assert(rep && rep.pixelsWide == 3 && rep.pixelsHigh == 2);
    assert(rep.bitsPerSample == 8 && rep.hasAlpha && rep.bitmapFormat == 0 && rep.bytesPerRow == 12);
    assert(!memcmp(rep.bitmapData, rgba, sizeof rgba));
}

static NSData *encode(NSBitmapImageRep *rep, CFStringRef type) {
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)data, type, 1, NULL);
    assert(dest);
    CGImageDestinationAddImage(dest, rep.CGImage, NULL);
    assert(CGImageDestinationFinalize(dest));
    CFRelease(dest);
    return data;
}

int main(void) {
    @autoreleasepool {
        NSBitmapImageRep *rep = bitmap(3, 2, YES, 0, 16);
        memcpy(rep.bitmapData, rgba, 12);
        memcpy(rep.bitmapData + 16, rgba + 12, 12);
        NSImage *image = container(rep);
        NSData *data = [image TIFFRepresentation];
        assert(data.length);
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        assert(source && CFEqual(CGImageSourceGetType(source), CFSTR("public.tiff")));
        CFRelease(source);
        check([NSBitmapImageRep imageRepWithData:encode(rep, CFSTR("public.png"))]);
        for (NSString *type in @[@"public.tiff", @"public.png", @"public.jpeg", @"com.compuserve.gif", @"com.microsoft.bmp"]) {
            NSData *full = encode(rep, (__bridge CFStringRef)type);
            assert([NSBitmapImageRep imageRepWithData:full]);
            NSBitmapImageRep *decoded = [[NSBitmapImageRep alloc] initWithData:full];
            assert(decoded.pixelsWide == 3 && decoded.pixelsHigh == 2 && decoded.bitmapData);
            NSMutableData *padded = [full mutableCopy];
            [padded appendBytes:"\0\0\xff\xff" length:4];
            assert([NSBitmapImageRep imageRepWithData:padded]);
            NSData *truncated = [full subdataWithRange:NSMakeRange(0, full.length - 1)];
            assert(![NSBitmapImageRep imageRepWithData:truncated]);
            assert(![[NSBitmapImageRep alloc] initWithData:truncated]);
        }

        // Mutating the original plane must affect only subsequent snapshots.
        rep.bitmapData[0] = 0;
        NSBitmapImageRep *changed = [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]];
        assert(changed && changed.bitmapData[0] == 0);
        check([NSBitmapImageRep imageRepWithData:data]);
        rep.bitmapData[0] = 255;
        NSBitmapImageRep *copy;
        @autoreleasepool {
            NSMutableData *input = [data mutableCopy];
            copy = [NSBitmapImageRep imageRepWithData:input];
            input.length = 0;
        }
        check(copy);

        NSBitmapImageRep *rgb = bitmap(1, 1, NO, 0, 0);
        rgb.bitmapData[2] = 255;
        NSBitmapImageRep *opaque = [NSBitmapImageRep imageRepWithData:[container(rgb) TIFFRepresentation]];
        assert(opaque && !memcmp(opaque.bitmapData, "\0\0\xff\xff", 4));
        NSBitmapImageRep *argb = bitmap(1, 1, YES, 3, 0); // straight alpha, alpha first
        argb.bitmapData[0] = 128;
        argb.bitmapData[1] = 255;
        NSBitmapImageRep *half = [NSBitmapImageRep imageRepWithData:[container(argb) TIFFRepresentation]];
        assert(half && !memcmp(half.bitmapData, "\x80\0\0\x80", 4));

        assert(![[NSImage new] TIFFRepresentation] && ![container(nil) TIFFRepresentation]);
        assert(![NSBitmapImageRep imageRepWithData:nil] && ![NSBitmapImageRep imageRepWithData:NSData.data]);
        assert(![NSBitmapImageRep imageRepWithData:[@"invalid" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert(![NSBitmapImageRep imageRepWithData:[data subdataWithRange:NSMakeRange(0, data.length / 2)]]);
        NSBitmapImageRep *wide = bitmap(16385, 1, YES, 0, 0);
        assert(![container(wide) TIFFRepresentation]);
        assert(![NSBitmapImageRep imageRepWithData:encode(wide, CFSTR("public.png"))]);
        assert(DeckBitmapSize(4096, 4096) && !DeckBitmapSize(4097, 4096));

        dispatch_group_t group = dispatch_group_create();
        for (int i = 0; i < 8; i++) {
            dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                assert(!NSThread.isMainThread);
                for (int j = 0; j < 8; j++) @autoreleasepool {
                    check([NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]]);
                }
            });
        }
        assert(!dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)));
        puts("PASS: AppKit TIFF snapshots, alpha, PNG, malformed and oversized images, worker threads");
    }
}
