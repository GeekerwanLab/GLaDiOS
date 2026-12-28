#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <CommonCrypto/CommonDigest.h>
#import <mach/mach.h>
#import <os/proc.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import "NativeGuest.h"
#import "DeckInput.h"

@interface DeckLabLanguage : NSObject
@property(class, nonatomic, readonly) BOOL usesChinese;
@property(class, nonatomic, readonly) UIColor *backgroundColor;
@property(class, nonatomic, readonly) UIColor *textColor;
@end

static NSString *labText(NSString *chinese, NSString *english) {
    return DeckLabLanguage.usesChinese ? chinese : english;
}

static FILE *report;
static NSString *documents;
static NSString *gameRoot;
static NSString *guestPath;
#if DECK_BG3
static NSString *sha256File(NSString *path);
#include "DeckBG3.inc"
#else
static NSString *const mainPath = @"Cyberpunk2077.app/Contents/MacOS/Cyberpunk2077";
static NSString *const gameFolder = @"Cyberpunk 2077";
static NSString *const title = @"赛博朋克 2077";
static NSString *const englishTitle = @"Cyberpunk 2077";
static const char *profile = "cyberpunk-2077";
#endif

#include "DeviceChecks.inc"

static NSString *sha256File(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return nil;
    CC_SHA256_CTX hash;
    CC_SHA256_Init(&hash);
    const size_t chunk = 2 * 1024 * 1024;
    NSMutableData *block = [NSMutableData dataWithLength:chunk];
    ssize_t n;
    while ((n = read(fd, block.mutableBytes, chunk)) > 0) {
        CC_SHA256_Update(&hash, block.mutableBytes, (CC_LONG)n);
    }
    close(fd);
    if (n < 0) return nil;
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &hash);
    NSMutableString *hex = [NSMutableString new];
    for (size_t i = 0; i < sizeof(digest); i++)
        [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static void publish(NSString *file, NSDictionary *info) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:info options:0 error:NULL];
    [data writeToFile:[documents stringByAppendingPathComponent:file] atomically:YES];
}

static BOOL checkInstall(BOOL full, void (^progress)(NSUInteger, NSUInteger)) {
    NSString *listPath =
        [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Guest/Source.json"];
    NSData *data = [NSData dataWithContentsOfFile:listPath];
    if (!data) return NO;
    NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![manifest isKindOfClass:NSDictionary.class] || !manifest[mainPath]) return NO;
    NSString *digest = sha256File(listPath);
    if (!digest) return NO;
#if !TARGET_OS_SIMULATOR
    if (!full) {
        NSData *prior =
            [NSData dataWithContentsOfFile:[documents stringByAppendingPathComponent:@"Verified.json"]];
        NSDictionary *receipt =
            prior ? [NSJSONSerialization JSONObjectWithData:prior options:0 error:NULL] : nil;
        if (![receipt isKindOfClass:NSDictionary.class] || ![receipt[@"full"] isEqual:@YES] ||
            ![receipt[@"source"] isEqualToString:digest]) {
            fprintf(report, "[deck] verify this installation before launching\n");
            return NO;
        }
    }
#endif
    NSUInteger checked = 0;
    unsigned long long bytes = 0;
    for (NSString *name in [manifest.allKeys sortedArrayUsingSelector:@selector(compare:)])
        @autoreleasepool {
            if (name.isAbsolutePath || [name.pathComponents containsObject:@".."]) return NO;
            NSString *path = [gameRoot stringByAppendingPathComponent:name];
            struct stat info;
            if (![path.stringByResolvingSymlinksInPath isEqualToString:path] ||
                lstat(path.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode) ||
                info.st_size != [manifest[name][@"size"] unsignedLongLongValue]) {
                fprintf(report, "[deck] file check failed %s\n", name.UTF8String);
                return NO;
            }
            BOOL executable = [name hasPrefix:[mainPath.pathComponents.firstObject stringByAppendingString:@"/"]];
#if DECK_BG3
            if ([name hasPrefix:@"Baldur's Gate 3.app/Contents/Data/"])
                executable = [name.pathExtension.lowercaseString isEqualToString:@"metallib"];
#endif
            if (full || executable) {
                if (![sha256File(path) isEqualToString:manifest[name][@"sha256"]]) {
                    fprintf(report, "[deck] SHA256 differs %s\n", name.UTF8String);
                    return NO;
                }
                checked++;
                bytes += info.st_size;
                if (full) progress(checked, manifest.count);
                if (full)
                    fprintf(report, "[deck] verified %lu of %lu, %llu MiB\n", (unsigned long)checked,
                            (unsigned long)manifest.count, bytes >> 20);
            }
        }
#if DECK_BG3
    if (!prepareBG3(manifest[mainPath][@"index"], digest, !full)) {
        fprintf(report, "[deck] file check failed for BG3 index or framework links\n");
        return NO;
    }
#endif
    if (full) {
        publish(
            @"Verified.json", @{
                @"full" : @YES,
                @"sha" : @(checked),
                @"size" : @(manifest.count),
                @"source" : digest,
                @"bytes" : @(bytes),
                @"time" : @(NSDate.date.timeIntervalSince1970)
            });
    }
    fprintf(report, "[deck] verified sha=%lu size=%lu bytes=%llu\n", (unsigned long)checked,
            (unsigned long)manifest.count, bytes);
    return YES;
}

static void heartbeat(void) {
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC, NSEC_PER_SEC / 4);
    dispatch_source_set_event_handler(timer, ^{
        task_vm_info_data_t data = {0};
        mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
        task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&data, &count);
        NGStartupStep step = ng_startup_step();
        fprintf(report, "[deck] %.1f step=%s %llu/%llu footprint=%lluMiB free=%zuMiB thermal=%ld\n",
                NSProcessInfo.processInfo.systemUptime, step.step ?: "host", step.done, step.total,
                (unsigned long long)(data.phys_footprint >> 20), os_proc_available_memory() >> 20,
                (long)NSProcessInfo.processInfo.thermalState);
        fflush(report);
    });
    dispatch_resume(timer);
}

@interface DeckLabScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) UILabel *label;
@end

@implementation DeckLabScene
#if DECK_BG3
- (void)sceneDidBecomeActive:(UIScene *)scene {
    if (report) fprintf(report, "[deck] active scene\n");
}
- (void)sceneWillResignActive:(UIScene *)scene {
    if (report) fprintf(report, "[deck] inactive scene\n");
}
#endif
- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)opts {
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = DeckLabLanguage.backgroundColor;
    self.window.rootViewController = vc;
    self.label = [[UILabel alloc] initWithFrame:vc.view.bounds];
    self.label.numberOfLines = 0;
    self.label.textColor = DeckLabLanguage.textColor;
    self.label.font = [UIFont systemFontOfSize:19 weight:UIFontWeightMedium];
    self.label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.label.textAlignment = NSTextAlignmentCenter;
    self.label.text = labText(@"GLaDiOS  ·  Mac 游戏测试\n\n请从 Mac 启动本次真机调试",
        @"GLaDiOS  ·  Mac Game Test\n\nStart the device test from your Mac.");
    [vc.view addSubview:self.label];
    [self.window makeKeyAndVisible];
    NSURL *dir = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                                      inDomains:NSUserDomainMask]
                     .firstObject;
    BOOL excluded = [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    documents = dir.path.stringByResolvingSymlinksInPath;
    gameRoot = [documents stringByAppendingPathComponent:gameFolder];
    guestPath = [gameRoot stringByAppendingPathComponent:mainPath];
    report = fopen([[documents stringByAppendingPathComponent:@"Session.log"] fileSystemRepresentation], "w");
    if (!report) return;
    setvbuf(report, NULL, _IOLBF, 0);
    NSArray *args = NSProcessInfo.processInfo.arguments;
    BOOL full = [args containsObject:@"--deck-verify"];
    BOOL run = [args containsObject:@"--deck-play"];
    NSDictionary *fs = [NSFileManager.defaultManager attributesOfFileSystemForPath:documents error:NULL];
    id<MTLDevice> metal = MTLCreateSystemDefaultDevice();
    checkMetal(metal);
    publish(@"Capacity.json", @{
        @"pid" : @(getpid()),
        @"excluded" : @(excluded),
        @"free" : fs[NSFileSystemFreeSize],
        @"app" : @(os_proc_available_memory()),
        @"gpu" : metal.name ?: @"",
        @"bc" : @(metal.supportsBCTextureCompression),
        @"time" : @(NSDate.date.timeIntervalSince1970)
    });
    if (!full && !run) return;
    if (full) unlink([[documents stringByAppendingPathComponent:@"Verified.json"] fileSystemRepresentation]);
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    self.label.text = labText(@"GLaDiOS  ·  Mac 游戏测试\n\n正在核验本机游戏文件…",
        @"GLaDiOS  ·  Mac Game Test\n\nVerifying local game files…");
    fprintf(report, "[deck] start %.3f full=%d play=%d\n", NSDate.date.timeIntervalSince1970, full, run);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL valid = checkInstall(full, ^(NSUInteger completed, NSUInteger total) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self.label.text =
                    [NSString stringWithFormat:labText(@"GLaDiOS  ·  Mac 游戏测试\n\n正在校验本机文件  %lu / %lu",
                        @"GLaDiOS  ·  Mac Game Test\n\nVerifying local files  %lu / %lu"),
                                               (unsigned long)completed, (unsigned long)total];
            });
        });
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!valid || !run) {
#if DECK_BG3
                NSString *success = labText(@"博德之门 3  ·  本机文件校验通过\n\n请保持 USB 连接，大型资源包将在读取时校验",
                    @"Baldur's Gate 3  ·  Local files verified\n\nKeep the USB cable connected. Large archives will be verified as they are read.");
#else
                NSString *success = labText(@"文件校验通过", @"Files verified.");
#endif
                self.label.text = valid ? success : labText(@"游戏文件不完整或版本不符，已停止",
                    @"Stopped because some files are missing or belong to a different version.");
                UIApplication.sharedApplication.idleTimerDisabled = NO;
                return;
            }
            self.label.text = [NSString stringWithFormat:
                    labText(@"GLaDiOS  ·  Mac 游戏测试\n\n正在为 Apple 芯片版《%@》准备运行环境…",
                        @"GLaDiOS  ·  Mac Game Test\n\nPreparing to run the Apple silicon version of %@…"),
                    labText(title, englishTitle)];
            [self performSelector:@selector(startGame) withObject:nil afterDelay:0.05];
        });
    });
}

- (void)startGame {
    if (chdir(gameRoot.fileSystemRepresentation) != 0) {
        self.label.text = labText(@"无法打开游戏目录", @"Couldn’t open the game folder.");
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        fprintf(report, "[deck] working directory errno=%d\n", errno);
        return;
    }
#if !TARGET_OS_SIMULATOR && !DECK_BG3
    NSString *alias = [gameRoot stringByAppendingPathComponent:@"archive/mac"];
    NSString *source = [gameRoot stringByAppendingPathComponent:@"archive/Mac"];
    struct stat a, b;
    int result = stat(alias.fileSystemRepresentation, &a);
    fprintf(report, "[deck] archive lookup %d errno=%d\n", result, errno);
    if (result != 0 && symlink("Mac", alias.fileSystemRepresentation) != 0)
        fprintf(report, "[deck] archive mapping errno=%d\n", errno);
    if (stat(alias.fileSystemRepresentation, &a) || stat(source.fileSystemRepresentation, &b) ||
        a.st_dev != b.st_dev || a.st_ino != b.st_ino || !S_ISDIR(b.st_mode)) {
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        self.label.text = labText(@"无法建立资源目录映射", @"Couldn’t map the game’s resource folder.");
        return;
    }
#endif
    dup2(fileno(report), STDERR_FILENO);
#if DECK_BG3
    fprintf(report, "[deck] launch scene=%ld active=%d\n", (long)self.window.windowScene.activationState,
            UIApplication.sharedApplication.applicationState == UIApplicationStateActive);
#endif
    dup2(fileno(report), STDOUT_FILENO);
    setvbuf(stdout, NULL, _IOLBF, 0);
    ng_set_profile_identifier(profile);
    // Resolve once, before the first CoreGraphics or AppKit query. The
    // virtual desktop already counts pixels, so it must not be tripled.
    CGSize panel = self.window.windowScene.screen.nativeBounds.size;
    Class<DeckSessionBridge> bridge = (Class)NSClassFromString(@"DeckMacSession");
    NSInteger pixelLimit = NSIntegerMax;
#if DECK_BG3
    // The system-wide Metal recommendation can exceed the whole app limit.
    // Leave space for the transition from the title to the 3D menu scene.
    size_t available = os_proc_available_memory() >> 20;
    if (available > 0 && available < 4096) {
        pixelLimit = 368640;
        setenv("TOLKARA_GPU_MEMORY_MB", "1024", 1);
    }
#endif
    CGSize size = [bridge modeForPanel:panel pixelLimit:pixelLimit];
    if (!bridge || size.width <= 0 || size.height <= 0) {
        self.label.text = labText(@"无法初始化 GLaDiOS 游戏界面", @"Couldn’t initialize the GLaDiOS game window.");
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        return;
    }
    NSString *mode = [NSString stringWithFormat:@"%.0fx%.0f", size.width, size.height];
    fprintf(report, "[deck] panel=%.0fx%.0f desktop=%s\n", panel.width, panel.height, mode.UTF8String);
    setenv("IDECK_MAC_DISPLAY", mode.UTF8String, 1);
    setenv("TOLKARA_BACKING_SCALE", "1", 1);
    setenv("TOLKARA_ADAPTERS", DeckMacAdapters(bridge, DECK_BG3 ? 1086940 : 1091500), 1);
    setenv("TOLKARA_LOCAL_SHADERS_ONLY", "1", 1);
    heartbeat();
    enableDiagnosticRequests();
    NSString *map = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Guest/libraries.json"];
    BOOL ok = ng_initialize(guestPath.fileSystemRepresentation,
                            NSBundle.mainBundle.privateFrameworksPath.fileSystemRepresentation,
                            map.fileSystemRepresentation, report, true);
#if DECK_BG3
    DeckFinishPacks();
#endif
    fprintf(report, "[deck] game returned ok=%d\n", ok);
    self.label.text = ok ? labText(@"游戏已退出", @"Game closed.") : labText(@"启动中止，请查看本次真机报告",
        @"Launch stopped. See the report for this device test.");
    UIApplication.sharedApplication.idleTimerDisabled = NO;
}
@end

@interface DeckLabApp : UIResponder <UIApplicationDelegate>
@end
@implementation DeckLabApp
- (UISceneConfiguration *)application:(UIApplication *)app
    configurationForConnectingSceneSession:(UISceneSession *)session
                                   options:(UISceneConnectionOptions *)opts {
    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"DeckLab"
                                                                  sessionRole:session.role];
    config.delegateClass = DeckLabScene.class;
    return config;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(DeckLabApp.class));
    }
}
