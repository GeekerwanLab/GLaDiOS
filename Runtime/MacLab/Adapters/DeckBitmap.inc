// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// In-memory AppKit conversions. Guests also call these on worker threads.
#import <ImageIO/ImageIO.h>

enum { DeckMaxBitmapPixels = 4096 * 4096, DeckMaxImageBytes = 80 * 1024 * 1024 };

static BOOL DeckBitmapSize(size_t width, size_t height) {
    return width && height && width <= 16384 && height <= 16384 && width * height <= DeckMaxBitmapPixels;
}

// The adapter's CGImage getter replaces a shared, borrowed snapshot. Take
// our own copy of the packed RGB(A) plane so encoding cannot invalidate it.
static CGImageRef DeckCreateBitmapSnapshot(NSBitmapImageRep *rep) {
    size_t width = rep.pixelsWide, height = rep.pixelsHigh;
    size_t bits = rep.bitsPerPixel, stride = rep.bytesPerRow;
    if (!DeckBitmapSize(width, height) || (bits != 24 && bits != 32) ||
        stride < width * (bits / 8) || stride > 4 * DeckMaxBitmapPixels / height ||
        rep.bytesPerPlane < (NSInteger)(stride * height) || !rep.bitmapData) return NULL;

    NSData *pixels = [NSData dataWithBytes:rep.bitmapData length:stride * height];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    if (!provider) return NULL;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate(width, height, 8, bits, stride, space, rep.ak_bitmapInfo,
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return image;
}

@implementation NSImage (DeckBitmap)
- (NSData *)TIFFRepresentation {
    @autoreleasepool {
        // Use the same first bitmap as CGImageForProposedRect:, at pixel resolution.
        for (NSImageRep *rep in self.representations) {
            if (![rep isKindOfClass:NSBitmapImageRep.class]) continue;
            CGImageRef image = DeckCreateBitmapSnapshot((NSBitmapImageRep *)rep);
            if (!image) return nil;
            NSMutableData *data = [NSMutableData data];
            CGImageDestinationRef destination = CGImageDestinationCreateWithData(
                (__bridge CFMutableDataRef)data, CFSTR("public.tiff"), 1, NULL);
            BOOL complete = NO;
            if (destination) {
                CGImageDestinationAddImage(destination, image, NULL);
                complete = CGImageDestinationFinalize(destination);
                CFRelease(destination);
            }
            CGImageRelease(image);
            return complete && data.length && data.length <= DeckMaxImageBytes ? [data copy] : nil;
        }
        return nil;
    }
}
@end

// ImageIO can report a complete first frame after filling missing rows in
// truncated files. Accept TIFF and the common guest formats checked below.
static BOOL DeckBitmapContainerComplete(CGImageSourceRef source, NSData *data) {
    CFStringRef type = CGImageSourceGetType(source);
    if (!type) return NO;
    if (CFEqual(type, CFSTR("public.tiff"))) return YES;
    const uint8_t *bytes = data.bytes;
    size_t length = data.length;
    if (CFEqual(type, CFSTR("com.microsoft.bmp"))) {
        uint32_t size;
        if (length < 6) return NO;
        memcpy(&size, bytes + 2, sizeof size);
        size = CFSwapInt32LittleToHost(size);
        return size >= 14 && size <= length;
    }
    // A guest may pass a padded buffer instead of the exact file length.
    while (length && (bytes[length - 1] == 0 || bytes[length - 1] == 0xff)) length--;
    if (CFEqual(type, CFSTR("public.png"))) {
        static const uint8_t end[] = {0, 0, 0, 0, 'I', 'E', 'N', 'D', 0xae, 0x42, 0x60, 0x82};
        return length >= sizeof end && !memcmp(bytes + length - sizeof end, end, sizeof end);
    }
    if (CFEqual(type, CFSTR("public.jpeg")))
        return length >= 2 && bytes[length - 2] == 0xff && bytes[length - 1] == 0xd9;
    if (CFEqual(type, CFSTR("com.compuserve.gif"))) return length && bytes[length - 1] == 0x3b;
    return NO;
}

// Inspect dimensions before decoding. Force decoding here so a partial
// image cannot become a seemingly valid, empty bitmap on the first draw.
static CGImageRef DeckCreateFirstBitmap(CGImageSourceRef source) {
    if (!CGImageSourceGetCount(source) || CGImageSourceGetStatus(source) != kCGImageStatusComplete) return NULL;
    NSDictionary *metadata = @{(__bridge id)kCGImageSourceShouldCache: @NO};
    NSDictionary *properties = CFBridgingRelease(
        CGImageSourceCopyPropertiesAtIndex(source, 0, (__bridge CFDictionaryRef)metadata));
    size_t width = [properties[(__bridge id)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    size_t height = [properties[(__bridge id)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    if (!DeckBitmapSize(width, height)) return NULL;

    NSDictionary *options = @{(__bridge id)kCGImageSourceShouldCacheImmediately: @YES};
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    if (!image) return NULL;
    if (CGImageSourceGetStatusAtIndex(source, 0) != kCGImageStatusComplete ||
        CGImageGetWidth(image) != width || CGImageGetHeight(image) != height) {
        CGImageRelease(image);
        return NULL;
    }
    return image;
}

@implementation NSBitmapImageRep (DeckBitmap)
+ (instancetype)imageRepWithData:(NSData *)data {
    return [[self alloc] initWithData:data];
}
// Some runners load a BMP splash through the initializer, even if its
// resource filename ends in .png. Check the bytes with the same decoder.
- (instancetype)initWithData:(NSData *)data {
    @autoreleasepool {
        if (![data isKindOfClass:NSData.class] || !data.length || data.length > DeckMaxImageBytes) return nil;
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        if (!source) return nil;
        CGImageRef image = DeckBitmapContainerComplete(source, data) ? DeckCreateFirstBitmap(source) : NULL;
        CFRelease(source);
        if (!image) return nil;
        // The adapter copies into its own top-first, premultiplied RGBA8 storage.
        self = [self initWithCGImage:image];
        CGImageRelease(image);
        return self;
    }
}
@end
