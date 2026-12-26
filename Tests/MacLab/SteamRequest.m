// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Exercise the production device reader with an isolated temporary home.
#import <Foundation/Foundation.h>
#include <assert.h>
#include <sys/file.h>
#include <fcntl.h>
static NSString *testHome;
#define NSHomeDirectory() testHome
#include "DeckSteamUSB.m"
#undef NSHomeDirectory

int main(int argc, char *argv[]) {
    @autoreleasepool {
        assert(argc == 2);
        testHome = [NSString stringWithUTF8String:argv[1]];
        NSFileManager *files = NSFileManager.defaultManager;
        NSString *dir = [testHome stringByAppendingPathComponent:@"Library/Caches"];
        assert([files createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *path = [dir stringByAppendingPathComponent:@"GLaDiOS-Mac-USB.plan"];
        NSString *lock = [dir stringByAppendingPathComponent:@"GLaDiOS-Mac-USB.lock"];
        DeckUSBPlan sample = {.version = DeckUSBVersion, .app = 2868840, .port = 50000};
        DeckUSBPlan received = {0};
        assert(DeckUSBConsume(sample.app, &received) == 0 && ![files fileExistsAtPath:lock]);
        NSData *bytes = [NSData dataWithBytes:&sample length:sizeof sample];
        assert([bytes writeToFile:path atomically:YES]);
        int fd = open(lock.fileSystemRepresentation, O_CREAT | O_RDWR, 0600);
        assert(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0);
        assert(DeckUSBConsume(sample.app, &received) == -1);
        assert([[NSData dataWithContentsOfFile:path] isEqual:bytes]);
        close(fd); // A lost writer connection also releases its lock.
        assert(DeckUSBConsume(3117820, &received) == 0);
        assert([[NSData dataWithContentsOfFile:path] isEqual:bytes]);
        assert(DeckUSBConsume(sample.app, &received) == 1 && !memcmp(&received, &sample, sizeof sample));
        assert(DeckUSBConsume(sample.app, &received) == 0 && ![files fileExistsAtPath:path]);
        assert([[bytes subdataWithRange:NSMakeRange(0, 2)] writeToFile:path atomically:YES]);
        assert(DeckUSBConsume(sample.app, &received) == -1);
        assert([files removeItemAtPath:path error:NULL]);
        assert([files createSymbolicLinkAtPath:path withDestinationPath:lock error:NULL]);
        assert(DeckUSBConsume(sample.app, &received) == -1 && [files fileExistsAtPath:lock]);
        puts("PASS: locked, mismatched, consumed, missing, partial and linked requests");
    }
    return 0;
}
