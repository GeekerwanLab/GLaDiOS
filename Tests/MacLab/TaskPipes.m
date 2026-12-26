// No task or process is launched. Exercise only the refusal path.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <assert.h>
#include <poll.h>
#include <unistd.h>

@interface TestStreams : NSObject
@property(strong) id standardOutput, standardError;
@end
@implementation TestStreams
@end

static void AKLog(NSString *format, ...) { (void)format; }
#include "Refusal.inc"

static void expectEOF(NSPipe *pipe) {
    int fd = pipe.fileHandleForReading.fileDescriptor;
    struct pollfd state = {.fd = fd, .events = POLLIN};
    assert(poll(&state, 1, 100) == 1);
    char c;
    assert(read(fd, &c, 1) == 0);
}

int main(void) {
    @autoreleasepool {
        TestStreams *streams = [TestStreams new];
        NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe];
        streams.standardOutput = out;
        streams.standardError = err;
        refuse(streams);
        assert(refused(streams));
        expectEOF(out);
        expectEOF(err);
        NSPipe *shared = [NSPipe pipe];
        streams.standardOutput = shared;
        streams.standardError = shared;
        refuse(streams);
        expectEOF(shared);
        NSPipe *owner = [NSPipe pipe];
        streams.standardOutput = owner.fileHandleForWriting;
        streams.standardError = nil;
        refuse(streams);
        assert(write(owner.fileHandleForWriting.fileDescriptor, "x", 1) == 1);
        char c;
        assert(read(owner.fileHandleForReading.fileDescriptor, &c, 1) == 1 && c == 'x');
        puts("PASS: EOF on refused task pipes, shared output, caller-owned handles");
    }
}
