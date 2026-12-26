// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#include <assert.h>
#include <dlfcn.h>

#if TEST_METAL_FACTORY
static unsigned requests;
@interface DemoGPU : NSObject
@end
@implementation DemoGPU
- (BOOL)isLowPower { return NO; }
@end
id MTLCreateSystemDefaultDevice(void) __attribute__((ns_returns_retained));
id MTLCreateSystemDefaultDevice(void) { requests++; return [DemoGPU new]; }
unsigned MetalFactoryRequests(void) { return requests; }
#else
static unsigned failures;
static void DeckMacRuntimeIssue(int32_t kind, int32_t code) {
    assert(kind == 8 && code == 1);
    failures++;
}
#include "PrepareMetal.inc"
int main(void) {
    @autoreleasepool {
        NSString *root = NSFileManager.defaultManager.currentDirectoryPath;
        NSString *adapter = [root stringByAppendingPathComponent:@"akMetal.dylib"];
        void *test = dlopen(adapter.fileSystemRepresentation, RTLD_LOCAL | RTLD_NOW | RTLD_FIRST);
        assert(test);
        unsigned (*count)(void) = (unsigned (*)(void))dlsym(test, "MetalFactoryRequests");
        assert(count && count() == 0);
        prepareUnityMetal(root, @{ @"/app/OtherUnityPlayer.dylib":@"test" });
        assert(!count() && !failures);
        NSDictionary *verified = @{ @"/app/Contents/Frameworks/UnityPlayer.dylib":@"test" };
        prepareUnityMetal([root stringByAppendingPathComponent:@"no-adapter"], verified);
        assert(failures == 1 && !count());
        prepareUnityMetal(root, verified);
        assert(count() == 1 && failures == 1);
        dlclose(test);
        puts("PASS: dynamic Unity Metal path uses the app's device factory before engine entry");
    }
    return 0;
}
#endif
