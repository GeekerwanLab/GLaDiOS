// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <assert.h>
#include <stdio.h>

#define NSImageRep CursorImageRep
#define NSBitmapImageRep CursorBitmap
#define NSImage CursorImage
#define NSCursor TestCursor
#define NSImageNameApplicationIcon TestApplicationIcon
@interface AKStubObject : NSObject @end
@implementation AKStubObject @end
#define AKLog(...) ((void)0)
static unsigned hidden;
static void AKCursorHide(void) { ++hidden; }
static void AKCursorUnhide(void) { --hidden; }

#include "Images.m"
#include "DeckCursors.inc"

static NSCursor *shape(size_t i) {
    switch (i) {
        case 0: return [NSCursor IBeamCursor];
        case 1: return [NSCursor resizeLeftRightCursor];
        case 2: return [NSCursor resizeUpDownCursor];
        case 3: return [NSCursor crosshairCursor];
        case 4: return [NSCursor pointingHandCursor];
        case 5: return [NSCursor openHandCursor];
        case 6: return [NSCursor closedHandCursor];
        default: return [NSCursor operationNotAllowedCursor];
    }
}

int main(void) {
    @autoreleasepool {
        NSCursor *initial = NSCursor.currentCursor;
        assert(initial == NSCursor.arrowCursor);
        [NSCursor hide];
        // Exercise concurrent first use, including lookups off the UI thread.
        static NSCursor *answers[128];
        dispatch_apply(128, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(size_t i) {
            @autoreleasepool { answers[i] = shape(i % 8); }
        });
        for (size_t i = 0; i < 128; ++i) assert(answers[i] == shape(i % 8));
        assert(NSCursor.currentCursor == initial && hidden == 1);
        NSMutableSet *pixels = [NSMutableSet set];
        for (size_t i = 0; i < 8; ++i) {
            NSCursor *cursor = shape(i);
            assert(cursor && cursor != initial && cursor.image);
            CGSize size = cursor.image.size;
            assert(size.width == 24 && size.height == 24);
            CGPoint point = cursor.hotSpot;
            assert(CGPointEqualToPoint(point, i == 4 ? CGPointMake(10, 2) : CGPointMake(12, 12)));
            NSBitmapImageRep *rep = (NSBitmapImageRep *)cursor.image.representations.firstObject;
            assert(rep.pixelsWide == 48 && rep.pixelsHigh == 48 && rep.hasAlpha);
            assert(rep.bitmapData && rep.bytesPerPlane > 0);
            [pixels addObject:[NSData dataWithBytes:rep.bitmapData length:rep.bytesPerPlane]];
            CGImageRef cg = [cursor.image CGImageForProposedRect:NULL context:nil hints:nil];
            assert(cg);
            CGPathRef path = AKCreateCursorPath(cg, size, point);
            assert(path && !CGPathIsEmpty(path));
            CGRect bounds = CGPathGetBoundingBox(path);
            assert(CGRectContainsPoint(bounds, CGPointZero));
            assert(bounds.size.width <= 32 && bounds.size.height <= 32);
            CGPathRelease(path);
            [cursor set];
            assert(NSCursor.currentCursor == cursor && hidden == 1);
        }
        assert(pixels.count == 8);
        [initial set];
        [NSCursor unhide];
        assert(NSCursor.currentCursor == initial && !hidden);
        puts("PASS: worker cursor lookup, stable shapes, bitmap silhouettes and hot spots");
    }
}
