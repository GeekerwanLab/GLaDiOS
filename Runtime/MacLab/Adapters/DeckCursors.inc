// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Standard cursors are queried during startup, sometimes from a worker.
// Keep the shape and logical hot spot together. Render into a private
// Core Graphics context without reading the screen or changing the pointer.
#import "Images.h"

typedef NS_ENUM(unsigned, DeckCursorKind) {
    DeckBeam, DeckHorizontal, DeckVertical, DeckCross, DeckPoint,
    DeckOpenPalm, DeckGrip, DeckProhibited, DeckCursorCount
};

static void DeckCursorLine(CGMutablePathRef path, CGFloat a, CGFloat b, CGFloat c, CGFloat d) {
    CGPathMoveToPoint(path, NULL, a, b);
    CGPathAddLineToPoint(path, NULL, c, d);
}

static CGPathRef DeckCursorShape(DeckCursorKind kind) CF_RETURNS_RETAINED;
static CGPathRef DeckCursorShape(DeckCursorKind kind) {
    CGMutablePathRef p = CGPathCreateMutable();
    if (!p) return NULL;
    switch (kind) {
        case DeckBeam:
            DeckCursorLine(p, 8, 3, 16, 3);
            DeckCursorLine(p, 12, 3, 12, 21);
            DeckCursorLine(p, 8, 21, 16, 21);
            break;
        case DeckVertical:
        case DeckHorizontal: {
            DeckCursorLine(p, 3, 12, 21, 12);
            for (int x = 3; x <= 21; x += 18) {
                int end = x == 3 ? 8 : 16;
                DeckCursorLine(p, end, 7, x, 12);
                CGPathAddLineToPoint(p, NULL, end, 17);
            }
            if (kind == DeckVertical) {
                CGAffineTransform rotation = CGAffineTransformMake(0, 1, -1, 0, 24, 0);
                CGPathRef turned = CGPathCreateCopyByTransformingPath(p, &rotation);
                CGPathRelease(p);
                return turned;
            }
            break;
        }
        case DeckCross:
            DeckCursorLine(p, 2, 12, 22, 12);
            DeckCursorLine(p, 12, 2, 12, 22);
            break;
        case DeckProhibited:
            CGPathAddEllipseInRect(p, NULL, CGRectMake(3, 3, 18, 18));
            DeckCursorLine(p, 6, 6, 18, 18);
            break;
        case DeckPoint: {
            const CGPoint hand[] = {{8,14},{8,4},{9,2},{11,2},{12,4},{12,10},
                {14,9},{16,10},{18,10},{21,12},{21,16},{18,22},{10,22},
                {3,14},{3,12},{5,12}};
            CGPathAddLines(p, NULL, hand, sizeof hand / sizeof *hand);
            CGPathCloseSubpath(p);
            break;
        }
        case DeckOpenPalm: {
            const CGPoint palm[] = {{6,13},{4,6},{5,5},{7,5},{10,11},{9,3},{11,2},
                {13,3},{13,10},{15,4},{17,4},{18,5},{17,12},{20,8},{22,9},
                {20,17},{17,22},{9,22},{2,14},{2,12},{4,12}};
            CGPathAddLines(p, NULL, palm, sizeof palm / sizeof *palm);
            CGPathCloseSubpath(p);
            break;
        }
        case DeckGrip: {
            const CGPoint grip[] = {{6,12},{5,8},{7,6},{9,7},{10,5},{13,5},
                {14,7},{17,6},{18,8},{20,8},{21,11},{20,16},{17,20},
                {9,20},{4,15},{3,12},{4,11}};
            CGPathAddLines(p, NULL, grip, sizeof grip / sizeof *grip);
            CGPathCloseSubpath(p);
            break;
        }
        default: CGPathRelease(p); return NULL;
    }
    return p;
}

static NSCursor *DeckMakeCursor(DeckCursorKind kind) {
    CGPathRef shape = DeckCursorShape(kind);
    if (!shape) return nil;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = space ? CGBitmapContextCreate(NULL, 48, 48, 8, 0, space,
                                  (CGBitmapInfo)kCGImageAlphaPremultipliedLast) : NULL;
    if (space) CGColorSpaceRelease(space);
    if (!ctx) { CGPathRelease(shape); return nil; }
    CGContextClearRect(ctx, CGRectMake(0, 0, 48, 48));
    CGContextTranslateCTM(ctx, 0, 48);
    CGContextScaleCTM(ctx, 2, -2);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    BOOL hand = kind == DeckPoint || kind == DeckOpenPalm || kind == DeckGrip;
    if (hand) {
        CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
        CGContextAddPath(ctx, shape);
        CGContextFillPath(ctx);
    }
    CGContextSetRGBStrokeColor(ctx, 0, 0, 0, 1);
    CGContextSetLineWidth(ctx, hand ? 1.5 : 3.5);
    CGContextAddPath(ctx, shape);
    CGContextStrokePath(ctx);
    if (!hand) {
        CGContextSetRGBStrokeColor(ctx, 1, 1, 1, 1);
        CGContextSetLineWidth(ctx, 1.5);
        CGContextAddPath(ctx, shape);
        CGContextStrokePath(ctx);
    }
    CGPathRelease(shape);
    CGImageRef pixels = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!pixels) return nil;
    NSImage *image = [[NSImage alloc] initWithCGImage:pixels size:CGSizeMake(24, 24)];
    CGImageRelease(pixels);
    CGPoint tip = kind == DeckPoint ? CGPointMake(10, 2) : CGPointMake(12, 12);
    return image ? [[NSCursor alloc] initWithImage:image hotSpot:tip] : nil;
}

static NSCursor *DeckCursor(DeckCursorKind kind) {
    static NSCursor *shapes[DeckCursorCount];
    static dispatch_once_t once[DeckCursorCount];
    dispatch_once(&once[kind], ^{ shapes[kind] = DeckMakeCursor(kind); });
    return shapes[kind] ?: NSCursor.arrowCursor;
}

@implementation NSCursor (DeckStandardShapes)
+ (NSCursor *)IBeamCursor { return DeckCursor(DeckBeam); }
+ (NSCursor *)resizeLeftRightCursor { return DeckCursor(DeckHorizontal); }
+ (NSCursor *)resizeUpDownCursor { return DeckCursor(DeckVertical); }
+ (NSCursor *)crosshairCursor { return DeckCursor(DeckCross); }
+ (NSCursor *)pointingHandCursor { return DeckCursor(DeckPoint); }
+ (NSCursor *)openHandCursor { return DeckCursor(DeckOpenPalm); }
+ (NSCursor *)closedHandCursor { return DeckCursor(DeckGrip); }
+ (NSCursor *)operationNotAllowedCursor { return DeckCursor(DeckProhibited); }
@end
