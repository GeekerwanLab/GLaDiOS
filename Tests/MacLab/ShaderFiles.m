// Test the file adapter using synthetic MTLB headers, never a real shader.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#include <assert.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#import "LibraryContainer.h"

static NSString *root;
static const char *AKGuestBundlePath(void) { return root.fileSystemRepresentation; }
typedef id<MTLLibrary> (*LibraryLoader)(id, SEL, dispatch_data_t, NSError *__autoreleasing *)
    __attribute__((ns_returns_retained));
static LibraryLoader originalLibraryLoader;
static void AKTraceMetalLibrary(id library) { (void)library; }
#define AKLog(...) ((void)0)
@protocol CompilationPolicy <NSObject>
@property BOOL shouldMaximizeConcurrentCompilation;
@end
@interface MobileDevice : NSObject @end
@implementation MobileDevice @end
@interface DesktopDevice : NSObject <CompilationPolicy>
@property BOOL shouldMaximizeConcurrentCompilation;
@end
@implementation DesktopDevice @end
#include "DeckMetalFile.inc"
#include "DeckHadesMetal.inc"

static void checkInMemory(NSData *original, NSData *expected) {
    dispatch_queue_t queue = dispatch_queue_create("test.shader.release", DISPATCH_QUEUE_SERIAL);
    dispatch_semaphore_t released = dispatch_semaphore_create(0);
    @autoreleasepool {
        void *storage = malloc(original.length);
        memcpy(storage, original.bytes, original.length);
        __attribute__((objc_precise_lifetime)) dispatch_data_t library =
            DeckShaderData(storage, original.length, queue, ^{
                dispatch_assert_queue(queue);
                free(storage);
                dispatch_semaphore_signal(released);
            });
        const void *bytes = NULL;
        size_t count = 0;
        __attribute__((objc_precise_lifetime)) dispatch_data_t view =
            dispatch_data_create_map(library, &bytes, &count);
        assert(view && count == expected.length && !memcmp(bytes, expected.bytes, count));
        assert(dispatch_semaphore_wait(released, DISPATCH_TIME_NOW) != 0);
        assert(!memcmp(storage, original.bytes, original.length));
    }
    assert(dispatch_semaphore_wait(released, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0);
    assert(dispatch_semaphore_wait(released, DISPATCH_TIME_NOW) != 0);
}

static void append(NSMutableData *data, const char *tag, const void *field, uint16_t size) {
    [data appendBytes:tag length:4];
    [data appendBytes:&size length:2];
    [data appendBytes:field length:size];
}

static NSMutableData *fixture(uint8_t revision) {
    const uint8_t header[16] = {'M', 'T', 'L', 'B', 1, 128, 2, 0, revision};
    const uint64_t sections[] = {220, 88, 104, 196, 0, 196, 0, 196, 24};
    const uint32_t table[] = {1, 104};
    const uint64_t offsets[3] = {0}, size = 24;
    const uint16_t version[4] = {2, revision - 2, 2, 2};
    const uint32_t module[] = {0x0b17c0de, 0, 20, 4, 0, 0xdec04342};
    uint8_t hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(module, sizeof(module), hash);
    NSMutableData *data = [NSMutableData dataWithBytes:header length:sizeof(header)];
    [data appendBytes:sections length:sizeof(sections)];
    [data appendBytes:table length:sizeof(table)];
    append(data, "HASH", hash, sizeof(hash));
    append(data, "OFFT", offsets, sizeof(offsets));
    append(data, "MDSZ", &size, sizeof(size));
    append(data, "VERS", version, sizeof(version));
    [data appendBytes:"ENDT" length:4];
    [data appendBytes:module length:sizeof(module)];
    assert(data.length == 220);
    return data;
}

int main(void) {
    @autoreleasepool {
        NSFileManager *fs = NSFileManager.defaultManager;
        root = fs.currentDirectoryPath.stringByResolvingSymlinksInPath;
        NSString *path = [root stringByAppendingPathComponent:@"Contents/Data/Shaders/Metal/Core.metallib"];
        assert([fs createDirectoryAtPath:path.stringByDeletingLastPathComponent
             withIntermediateDirectories:YES attributes:nil error:NULL]);
        for (uint8_t version = 4; version <= 5; version++) {
            NSMutableData *source = fixture(version);
            checkInMemory(source, AKLocalMetalLibraryData(source));
            assert([source writeToFile:path atomically:YES]);
            assert([DeckShaderFile(path.lowercaseString) isEqual:path]);
            assert(!DeckShaderFile([path stringByAppendingString:@".bak"]));
            dispatch_data_t mapped = DeckShaderMapping(path);
            assert(mapped && dispatch_data_get_size(mapped) == source.length);
            const void *bytes = NULL;
            size_t length = 0;
            dispatch_data_t view = dispatch_data_create_map(mapped, &bytes, &length);
            assert(view && length == source.length);
            assert(!memcmp(bytes, AKLocalMetalLibraryData(source).bytes, length));
            assert(!memcmp((const char *)bytes + 16, (const char *)source.bytes + 16, length - 16));
            assert([[NSData dataWithContentsOfFile:path] isEqual:source]);
            ((uint8_t *)source.mutableBytes)[104] ^= 1;
            checkInMemory(source, source);
            assert([source writeToFile:path atomically:YES]);
            assert(!DeckShaderMapping(path));
        }
        assert(!AKLocalMetalLibraryData(fixture(6)));
        checkInMemory(fixture(6), fixture(6));
        NSData *other = [@"ordinary data" dataUsingEncoding:NSUTF8StringEncoding];
        checkInMemory(other, other);
        assert([fs removeItemAtPath:path error:NULL]);
        assert([fs createSymbolicLinkAtPath:path withDestinationPath:@"/dev/null" error:NULL]);
        assert(!DeckShaderFile(path) && !DeckShaderMapping(path));
        DeckInstallCompilationHint(MobileDevice.class);
        DeckInstallCompilationHint(DesktopDevice.class);
        id<CompilationPolicy> system = (id)[MobileDevice new];
        system.shouldMaximizeConcurrentCompilation = YES;
        assert(!system.shouldMaximizeConcurrentCompilation);
        id<CompilationPolicy> desktop = [DesktopDevice new];
        desktop.shouldMaximizeConcurrentCompilation = YES;
        assert(desktop.shouldMaximizeConcurrentCompilation);

        DeckInstallLibraryFiles(Nil);
        puts("PASS: file and dispatch libraries, module hashes, read-only originals and release queues");
    }
    return 0;
}
