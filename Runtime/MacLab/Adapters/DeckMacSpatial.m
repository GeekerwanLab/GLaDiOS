// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import "DeckInput.h"
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#if !TARGET_OS_SIMULATOR
#import <MetalFX/MetalFX.h>
#import <objc/runtime.h>

// Keep the game's drawable, size and presentation untouched. Render into a
// second surface inside that layer, below the host's controls and menu.
@interface DeckMacSpatialPresenter : NSObject <DeckMacSpatialSource>
- (id<CAMetalDrawable>)encode:(id<CAMetalDrawable>)frame command:(id<MTLCommandBuffer>)command;
@end

// A perceptual scaler needs the stored sRGB bytes. Passing sRGB textures
// directly can create transient views inside MetalFX which an unretained
// game command buffer no longer owns by commit. Hold our own paired views.
static MTLPixelFormat workingFormat(MTLPixelFormat format) {
    switch (format) {
        case MTLPixelFormatBGRA8Unorm_sRGB: return MTLPixelFormatBGRA8Unorm;
        case MTLPixelFormatBGR10_XR_sRGB: return MTLPixelFormatBGR10_XR;
        case MTLPixelFormatBGRA10_XR_sRGB: return MTLPixelFormatBGRA10_XR;
        default: return format;
    }
}

static id<MTLTexture> workingView(id<MTLTexture> texture) {
    MTLPixelFormat format = workingFormat(texture.pixelFormat);
    if (format == texture.pixelFormat) return texture;
    return [texture newTextureViewWithPixelFormat:format];
}

static id<MTLFXSpatialScaler> makeScaler(id<MTLDevice> device, MTLPixelFormat format, CGSize input, CGSize output) {
    if (!device || ![MTLFXSpatialScalerDescriptor supportsDevice:device] ||
        !(input.width >= 1 && input.height >= 1 && output.width > input.width && output.height > input.height &&
          output.width <= MIN(16384, input.width * 2) && output.height <= MIN(16384, input.height * 2))) return nil;
    MTLFXSpatialScalerDescriptor *desc = [MTLFXSpatialScalerDescriptor new];
    switch (format) {
        case MTLPixelFormatBGRA8Unorm:
        case MTLPixelFormatBGRA8Unorm_sRGB:
        case MTLPixelFormatBGR10_XR_sRGB:
        case MTLPixelFormatBGRA10_XR_sRGB:
        case MTLPixelFormatRGB10A2Unorm:
        case MTLPixelFormatBGR10A2Unorm:
            desc.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
            break;
        case MTLPixelFormatBGRA10_XR:
        case MTLPixelFormatBGR10_XR:
        case MTLPixelFormatRGBA16Float:
            desc.colorProcessingMode = MTLFXSpatialScalerColorProcessingModeHDR;
            break;
        default: return nil;
    }
    desc.inputWidth = input.width;
    desc.inputHeight = input.height;
    desc.outputWidth = output.width;
    desc.outputHeight = output.height;
    desc.colorTextureFormat = desc.outputTextureFormat = workingFormat(format);
    return [desc newSpatialScalerWithDevice:device];
}

// CAMetalDrawable textures can be shared or lack a usage required by
// MetalFX. Use tracked private intermediates only where required.
static id<MTLTexture> compatibleTexture(id<MTLTexture> texture, MTLTextureUsage usage, BOOL output,
                                        id<MTLTexture> cached) {
    if ((!output || texture.storageMode == MTLStorageModePrivate) &&
        (texture.usage == MTLTextureUsageUnknown || (texture.usage & usage) == usage)) return texture;
    if (cached) return cached;
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:texture.pixelFormat
        width:texture.width height:texture.height mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = usage;
    return [texture.device newTextureWithDescriptor:desc];
}

static BOOL copyFrame(id<MTLCommandBuffer> command, id<MTLTexture> from, id<MTLTexture> to) {
    if (from == to) return YES;
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    if (!blit) return NO;
    [blit copyFromTexture:from toTexture:to];
    [blit endEncoding];
    return YES;
}

// Games may schedule presentation before finishing their encoders. Only
// append the pass at commit, using that command's queue and timing mode.
@interface DeckMacSpatialFrame : NSObject
@property(nonatomic, strong) DeckMacSpatialPresenter *presenter;
@property(nonatomic, strong) id<CAMetalDrawable> frame;
@property(nonatomic) SEL mode;
@property(nonatomic) CFTimeInterval time;
@end
@implementation DeckMacSpatialFrame
@end

static char presenterKey, frameKey;
static __weak DeckMacSpatialPresenter *current;
static void (*originalPresent)(id, SEL, id<MTLDrawable>);
static void (*originalAt)(id, SEL, id<MTLDrawable>, CFTimeInterval);
static void (*originalAfter)(id, SEL, id<MTLDrawable>, CFTimeInterval);
static void (*originalCommit)(id, SEL);

static void remember(id command, SEL mode, id<MTLDrawable> frame, CFTimeInterval time) {
    if (![frame respondsToSelector:@selector(layer)]) return;
    id<CAMetalDrawable> drawable = (id<CAMetalDrawable>)frame;
    DeckMacSpatialPresenter *presenter = objc_getAssociatedObject(drawable.layer, &presenterKey);
    if (!presenter || objc_getAssociatedObject(command, &frameKey)) return;
    DeckMacSpatialFrame *item = [DeckMacSpatialFrame new];
    item.presenter = presenter;
    item.frame = drawable;
    item.mode = mode;
    item.time = time;
    objc_setAssociatedObject(command, &frameKey, item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void present(id command, SEL mode, id<MTLDrawable> frame) {
    remember(command, mode, frame, 0);
    originalPresent(command, mode, frame);
}
static void presentAt(id command, SEL mode, id<MTLDrawable> frame, CFTimeInterval time) {
    remember(command, mode, frame, time);
    originalAt(command, mode, frame, time);
}
static void presentAfter(id command, SEL mode, id<MTLDrawable> frame, CFTimeInterval time) {
    remember(command, mode, frame, time);
    originalAfter(command, mode, frame, time);
}
static void commit(id<MTLCommandBuffer> command, SEL selector) {
    DeckMacSpatialFrame *item = objc_getAssociatedObject(command, &frameKey);
    if (item) {
        objc_setAssociatedObject(command, &frameKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        id<CAMetalDrawable> output = [item.presenter encode:item.frame command:command];
        if (output) {
            if (item.mode == @selector(presentDrawable:atTime:)) originalAt(command, item.mode, output, item.time);
            else if (item.mode == @selector(presentDrawable:afterMinimumDuration:)) originalAfter(command, item.mode, output, item.time);
            else originalPresent(command, item.mode, output);
        }
    }
    originalCommit(command, selector);
}

// Only the active game subscribes. Preserve the original IMPs across a
// detach so an invocation that is already running can always forward.
static Class commandClass;
static BOOL observeCommands(Class cls, BOOL enabled) {
    if (!cls || (commandClass && commandClass != cls)) return NO;
    SEL names[] = {@selector(commit), @selector(presentDrawable:), @selector(presentDrawable:atTime:),
                   @selector(presentDrawable:afterMinimumDuration:)};
    IMP observers[] = {(IMP)commit, (IMP)present, (IMP)presentAt, (IMP)presentAfter};
    IMP *originals[] = {(IMP *)&originalCommit, (IMP *)&originalPresent, (IMP *)&originalAt, (IMP *)&originalAfter};
    for (int i = 0; i < 4; ++i) {
        Method method = class_getInstanceMethod(cls, names[i]);
        if (!method) return NO;
        IMP impl = method_getImplementation(method);
        if (!commandClass) *originals[i] = impl;
        if (enabled && impl != *originals[i]) return NO;
    }
    commandClass = cls;
    for (int i = 0; i < 4; ++i) {
        Method method = class_getInstanceMethod(cls, names[i]);
        if (enabled || method_getImplementation(method) == observers[i])
            class_replaceMethod(cls, names[i], enabled ? observers[i] : *originals[i], method_getTypeEncoding(method));
    }
    return YES;
}

@implementation DeckMacSpatialPresenter {
    __weak CAMetalLayer *_input;
    CAMetalLayer *_output;
    NSObject *_encoding;
    id<MTLFXSpatialScaler> _scaler;
    id<MTLTexture> _readable, _writable;
    __weak id<MTLCommandQueue> _queue;
    BOOL _originalOnly, _stopped;
    NSUInteger _presented;
    NSInteger _failure;
    CFTimeInterval _lastSubmission, _lastPresentation;
}

+ (instancetype)sourceForLayer:(CALayer *)layer outputSize:(CGSize)size {
    if (![layer isKindOfClass:CAMetalLayer.class]) return nil;
    CAMetalLayer *input = (CAMetalLayer *)layer;
    id<MTLDevice> device = input.device;
    id<MTLFXSpatialScaler> scaler = makeScaler(device, input.pixelFormat, input.drawableSize, size);
    if (!scaler) return nil;
    [current stop];
    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (!observeCommands(object_getClass(queue.commandBuffer), YES)) return nil;

    DeckMacSpatialPresenter *source = [self new];
    source->_input = input;
    source->_originalOnly = input.framebufferOnly;
    source->_encoding = [NSObject new];
    source->_scaler = scaler;
    CAMetalLayer *output = [CAMetalLayer layer];
    source->_output = output;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    output.name = @"GLaDiOS.mac.spatial.output";
    output.device = device;
    output.pixelFormat = input.pixelFormat;
    output.colorspace = input.colorspace;
    output.wantsExtendedDynamicRangeContent = input.wantsExtendedDynamicRangeContent;
    output.framebufferOnly = NO;
    output.opaque = input.opaque;
    output.frame = input.bounds;
    output.drawableSize = size;
    input.framebufferOnly = NO;
    [input insertSublayer:output atIndex:0];
    [CATransaction commit];
    current = source;
    objc_setAssociatedObject(input, &presenterKey, source, OBJC_ASSOCIATION_RETAIN);
    return source;
}

- (void)stop {
    @synchronized (self) { _stopped = YES; }
    if (current != self) return;
    current = nil;
    CAMetalLayer *input = _input;
    if (input) objc_setAssociatedObject(input, &presenterKey, nil, OBJC_ASSOCIATION_RETAIN);
    observeCommands(commandClass, NO);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [_output removeFromSuperlayer];
    if (_originalOnly) input.framebufferOnly = YES;
    [CATransaction commit];
}

- (NSUInteger)presentedFrames { @synchronized (self) { return _presented; } }
- (NSInteger)failure { @synchronized (self) { return _failure; } }

- (void)fail:(NSInteger)code {
    @synchronized (self) { if (!_stopped && !_failure) _failure = code; }
}

- (void)presented:(CFTimeInterval)time {
    if (time <= 0 || !isfinite(time)) return;
    @synchronized (self) {
        if (_stopped || _failure) return;
        ++_presented;
        _lastPresentation = MAX(time, _lastPresentation);
    }
}

// A loading screen can pause for much longer than a few seconds. Reveal
// the original in that case, keeping the subscription for the next frame.
// Changes to the layer tree occur only during the main thread's poll.
- (BOOL)refreshAtTime:(CFTimeInterval)now {
    BOOL idle, active;
    @synchronized (self) {
        if (_stopped || _failure) return NO;
        idle = _lastSubmission > 0 && now - _lastSubmission > 3;
        active = !idle && _presented > 0 && now - _lastPresentation <= 3;
    }
    if (_output.hidden != idle) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _output.hidden = idle;
        [CATransaction commit];
    }
    return active;
}

- (id<CAMetalDrawable>)encode:(id<CAMetalDrawable>)frame command:(id<MTLCommandBuffer>)command {
    @synchronized (self) { if (_stopped || _failure) return nil; }
    id<MTLTexture> color = frame.texture;
    id<MTLFXSpatialScaler> scaler = _scaler;
    // A drawable acquired before activation can still be framebuffer-only.
    if (!color || color.framebufferOnly || color.device != command.device ||
        color.width != scaler.inputWidth || color.height != scaler.inputHeight ||
        color.pixelFormat != _output.pixelFormat) return nil;
    color = workingView(color);
    if (!color || color.pixelFormat != scaler.colorTextureFormat) return nil;
    // Never hold the state lock while waiting for a drawable from CA.
    id<CAMetalDrawable> next = [_output nextDrawable];
    if (!next) return nil;
    id<MTLTexture> target = workingView(next.texture);
    // Serialize the scaler and its scratch textures only. CA may be running
    // the previous presentation callback while registering a new one.
    // Never call Metal or CA under the state lock taken by those callbacks.
    @synchronized (_encoding) {
        @synchronized (self) { if (_stopped || _failure) return nil; }
        if (target.width != scaler.outputWidth || target.height != scaler.outputHeight ||
            target.pixelFormat != scaler.outputTextureFormat || target.framebufferOnly) {
            [self fail:1];
            return nil;
        }
        if (_queue != command.commandQueue) {
            _queue = command.commandQueue;
            _readable = _writable = nil;
        }
        id<MTLTexture> from = compatibleTexture(color, scaler.colorTextureUsage, NO, _readable);
        id<MTLTexture> to = compatibleTexture(target, scaler.outputTextureUsage, YES, _writable);
        if (!from || !to || !copyFrame(command, color, from)) {
            [self fail:2];
            return nil;
        }
        if (from != color) _readable = from;
        if (to != target) _writable = to;
        // Games using unretained command buffers must not outlive our
        // inputs, output or scaler, even when the menu switches them off.
        [command addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
            (void)frame; (void)next; (void)color; (void)target; (void)from; (void)to; (void)scaler;
            if (buffer.status == MTLCommandBufferStatusError) [self fail:3];
        }];
        scaler.inputContentWidth = color.width;
        scaler.inputContentHeight = color.height;
        scaler.colorTexture = from;
        scaler.outputTexture = to;
        [scaler encodeToCommandBuffer:command];
        scaler.colorTexture = nil;
        scaler.outputTexture = nil;
        if (!copyFrame(command, to, target)) {
            [self fail:4];
            return nil;
        }
    }
    [next addPresentedHandler:^(id<MTLDrawable> drawable) { [self presented:drawable.presentedTime]; }];
    CFTimeInterval now = CACurrentMediaTime();
    @synchronized (self) {
        if (_stopped || _failure) return nil;
        _lastSubmission = MAX(_lastSubmission, now);
    }
    return next;
}
@end
#endif
