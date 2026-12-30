#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <assert.h>
static unsigned invalid, registered;
void DeckTrackTexelBufferClass(Class cls) { assert(cls); ++registered; }
#define AKLog(...) ((void)++invalid)
#include "Adapters/DeckSharedBuffer.inc"

@interface TestBuffer : NSObject
@property MTLStorageMode storageMode;
@property NSUInteger length;
@end
@implementation TestBuffer
@end
@interface WithMethod : TestBuffer
@property NSUInteger calls;
@end
@implementation WithMethod
- (void)didModifyRange:(NSRange)range { _calls += range.length; }
@end

int main(void) {
    @autoreleasepool {
        WithMethod *shared = [WithMethod new], *other = [WithMethod new];
        shared.storageMode = MTLStorageModeShared;
        shared.length = 32;
        other.storageMode = MTLStorageModePrivate;
        allowModifiedRange((id)other);
        [other didModifyRange:NSMakeRange(0, 1)];
        assert(other.calls == 1);
        allowModifiedRange((id)shared);
        allowModifiedRange((id)shared);
        [shared didModifyRange:NSMakeRange(5, 27)];
        assert(!shared.calls && !invalid);
        [shared didModifyRange:NSMakeRange(32, NSUIntegerMax)];
        [shared didModifyRange:NSMakeRange(NSUIntegerMax, 1)];
        assert(!shared.calls && invalid == 2);
        [other didModifyRange:NSMakeRange(0, 2)];
        assert(other.calls == 3);
        TestBuffer *absent = [TestBuffer new];
        absent.storageMode = MTLStorageModeShared;
        absent.length = 4;
        assert(![absent respondsToSelector:@selector(didModifyRange:)]);
        allowModifiedRange((id)absent);
        SEL range = @selector(didModifyRange:);
        ((DeckBufferRange)[absent methodForSelector:range])(absent, range, NSMakeRange(0, 4));
        assert(invalid == 2 && registered == 2);
        puts("PASS: Shared storage with present and absent methods, private forwarding and range checks");
    }
    return 0;
}
