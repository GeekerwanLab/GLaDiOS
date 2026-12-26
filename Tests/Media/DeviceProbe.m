/* SPDX-License-Identifier: GPL-3.0-only
 * Standalone iOS test application. No Wine boot, game, microphone or network. */
#import "DeckAudioSession.h"
#import "DeckHDRLayer.h"
#import "DriverProbe.h"

static uint32_t pqCode(double nits)
{
    double p = pow(nits / 10000.0, 2610.0 / 16384.0);
    double v = pow((3424.0/4096.0 + 2413.0/128.0*p) / (1 + 2392.0/128.0*p), 2523.0/32.0);
    return (uint32_t)lrint(1023*v);
}

static NSDictionary *testLayer(UIView *view)
{
    const DeckHDR10 meta = {{35400,14600}, {8500,39850}, {6550,2300}, {15635,16450}, 1000,1,1000,400};
    id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
    CAMetalLayer *layer = [CAMetalLayer layer];
    layer.device = gpu;
    layer.opaque = YES;
    layer.frame = view.bounds;
    [view.layer addSublayer:layer];
    layer.framebufferOnly = NO;
    layer.pixelFormat = MTLPixelFormatRGB10A2Unorm;
    layer.drawableSize = CGSizeMake(640, 64);
    BOOL supported = deck_hdr_supported(layer);
    BOOL set = supported && deck_apply_hdr(layer, YES, &meta);
    BOOL pq = set && layer.colorspace && CFEqual(CGColorSpaceGetName(layer.colorspace), kCGColorSpaceITUR_2100_PQ);
    BOOL edr = layer.wantsExtendedDynamicRangeContent && layer.EDRMetadata;
    BOOL match = NO;
    if (set) {
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        id<MTLTexture> target = drawable.texture;
        if (target && target.width == 640 && target.height == 64 && target.pixelFormat == MTLPixelFormatRGB10A2Unorm) {
            NSUInteger length = 640 * 64 * 4;
            id<MTLBuffer> src = [gpu newBufferWithLength:length options:MTLResourceStorageModeShared];
            id<MTLBuffer> dst = [gpu newBufferWithLength:length options:MTLResourceStorageModeShared];
            if (!src || !dst) return @{@"match":@NO};
            uint32_t *words = src.contents;
            const double steps[] = {0,0.01,0.1,1,5,10,18,50,100,203};
            for (int y = 0; y < 64; ++y) for (int x = 0; x < 640; ++x) {
                uint32_t p = pqCode(steps[x/64]);
                words[y*640+x] = 0xc0000000u | p | (p << 10) | (p << 20);
            }
            /* Single pixels test peaks and channel order, no full-screen flash. */
            words[0] = 0xc0000000u | pqCode(400) | (pqCode(1000) << 10) | (pqCode(4000) << 20);
            words[1] = 0xc0000000u | pqCode(10000);
            id<MTLCommandQueue> queue = [gpu newCommandQueue];
            id<MTLCommandBuffer> cb = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = cb.blitCommandEncoder;
            MTLSize size = MTLSizeMake(640, 64, 1);
            MTLOrigin origin = MTLOriginMake(0, 0, 0);
            [blit copyFromBuffer:src sourceOffset:0 sourceBytesPerRow:640*4 sourceBytesPerImage:length
                      sourceSize:size toTexture:target destinationSlice:0 destinationLevel:0 destinationOrigin:origin];
            [blit copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:origin sourceSize:size
                         toBuffer:dst destinationOffset:0 destinationBytesPerRow:640*4 destinationBytesPerImage:length];
            [blit endEncoding];
            [cb presentDrawable:drawable];
            [cb commit];
            [cb waitUntilCompleted];
            match = cb.status == MTLCommandBufferStatusCompleted && !memcmp(src.contents, dst.contents, length);
        }
    }
    CAMetalLayer *alternate = [CAMetalLayer layer];
    alternate.device = gpu;
    alternate.pixelFormat = MTLPixelFormatBGRA8Unorm;
    BOOL reject = !deck_apply_hdr(alternate, YES, NULL);
    alternate.pixelFormat = MTLPixelFormatRGB10A2Unorm;
    BOOL defaults = deck_apply_hdr(alternate, YES, NULL) && alternate.EDRMetadata && alternate.wantsExtendedDynamicRangeContent;
    BOOL clear = deck_apply_hdr(alternate, NO, NULL) && !alternate.EDRMetadata && !alternate.wantsExtendedDynamicRangeContent
        && CFEqual(CGColorSpaceGetName(alternate.colorspace), kCGColorSpaceSRGB);
    return @{@"supported":@(supported), @"pq":@(pq), @"edrMetadata":@(edr), @"match":@(match),
             @"reject8":@(reject), @"default":@(defaults), @"clear":@(clear)};
}

@interface ProbeScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation ProbeScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts
{
    UIWindowScene *ws = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:ws];
    UIViewController *vc = [UIViewController new];
    self.window.rootViewController = vc;
    vc.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel *title = [UILabel new], *report = [UILabel new];
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle1];
    title.text = @"GLaDiOS 音视频自检";
    report.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    report.numberOfLines = 0;
    report.text = @"正在检查声道和显示输出…";
    UIView *strip = [UIView new];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title,strip,report]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 20;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [strip.heightAnchor constraintEqualToConstant:32],
        [stack.widthAnchor constraintEqualToConstant:280],
        [stack.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor]
    ]];
    [self.window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSDictionary *hdr = testLayer(strip);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            AVAudioSession *a = AVAudioSession.sharedInstance;
            [a setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:NULL];
            [a setSupportsMultichannelContent:YES error:NULL];
            [a setActive:YES error:NULL];
            deck_refresh_audio(a, YES);
            DeckDriverResult r = deck_probe_driver();
            [a setActive:NO error:NULL];
            NSMutableArray *channels = [NSMutableArray array];
            BOOL energy = YES;
            for (int i = 0; i < 6; ++i) {
                double left = r.energy[i][0], right = r.energy[i][1];
                energy &= isfinite(left) && isfinite(right) && left + right > 1e-5;
                if (i == DeckFL || i == DeckLS) energy &= left > right;
                if (i == DeckFR || i == DeckRS) energy &= right > left;
                if (i == DeckCenter || i == DeckLFE) energy &= left > 0 && right > 0;
                [channels addObject:@[@(left), @(right)]];
            }
            BOOL audioOK = energy && r.layout && r.spatial && r.bypass && r.pause && r.consumed && r.output &&
                           r.stereo && r.resume && r.reset;
            dispatch_async(dispatch_get_main_queue(), ^{
                BOOL hdrOK = YES;
                for (NSNumber *result in hdr.allValues) hdrOK &= result.boolValue;
                NSDictionary *result = @{
                    @"hdr":hdr, @"audioOK":@(audioOK), @"hdrOK":@(hdrOK), @"energy":channels,
                    @"driver":@{@"layout":@(r.layout), @"spatial":@(r.spatial), @"bypass":@(r.bypass), @"pause":@(r.pause),
                                @"consumed":@(r.consumed), @"output":@(r.output), @"stereo":@(r.stereo),
                                @"resume":@(r.resume), @"reset":@(r.reset)},
                    @"potential":@(ws.screen.potentialEDRHeadroom), @"current":@(ws.screen.currentEDRHeadroom)
                };
                NSURL *url = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory
                    inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"Probe.json"];
                [[NSJSONSerialization dataWithJSONObject:result options:0 error:NULL] writeToURL:url atomically:YES];
                report.text = [NSString stringWithFormat:@"5.1 空间音频　%@\nHDR10 · BT.2020/PQ　%@\n\n测试使用离线声道脉冲和 10 位色阶，不播放游戏声音。",
                               audioOK ? @"通过" : @"未验证", hdrOK ? @"通过" : @"未验证"];
            });
        });
    });
}
@end

@interface ProbeApp : UIResponder <UIApplicationDelegate>
@end
@implementation ProbeApp
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session
                              options:(UISceneConnectionOptions *)opts
{
    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"Probe" sessionRole:session.role];
    config.delegateClass = ProbeScene.class;
    return config;
}
@end
int main(int argc, char **argv)
{
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(ProbeApp.class)); }
}
