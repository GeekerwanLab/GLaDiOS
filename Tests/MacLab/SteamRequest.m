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
        uint8_t untouched = 0x51;
        uint32_t count = 33;
        assert(!DeckDeclineIssuance(NULL, &untouched, 1, &count));
        assert(!count && untouched == 0x51);
        assert(!DeckDeclineIssuance(NULL, NULL, -1, NULL));
        assert(DeckDeclineValidation(NULL, NULL, 0, 0) != 0);
        assert(DeckDeclineValidation(NULL, &untouched, 1, 1) != 0);
        assert(!DeckUSBExport("SteamAPI_ISteamUser_GetAuthSessionTicket"));
        assert(!DeckUSBExport("SteamAPI_ISteamUser_BeginAuthSession"));
        assert(!DeckUSBExport("SteamAPI_ISteamUser_CancelAuthTicket"));
        assert(!DeckUSBExport("SteamAPI_ISteamUser_EndAuthSession"));
        assert(DeckUSBExport("SteamAPI_ISteamUser_UserHasLicenseForApp"));
        assert(usb_SteamAPI_ISteamUser_UserHasLicenseForApp(NULL, 1, 457140) == 2);
        assert(DeckUSBExport("SteamAPI_ISteamApps_BIsDlcInstalled"));
        assert(DeckUSBExport("SteamAPI_ISteamApps_BIsSubscribed"));
        // Only an exact SDK image in the selected session receives the
        // failure-only handlers. Normal local resolution stays unchanged.
        const char *testImage = "/sample/Library.dylib";
        const char *issue = "SteamAPI_ISteamUser_GetAuthSessionTicket";
        const char *check = "SteamAPI_ISteamUser_UserHasLicenseForApp";
        const char *activate = "SteamAPI_ISteamInput_ActivateActionSet";
        void *symbol = &untouched;
        assert(DeckUSBResolve(testImage, issue, symbol) == symbol);
        deckUSBImage = @(testImage);
        assert(DeckUSBResolve(testImage, check, symbol) == NULL);
        assert(DeckUSBResolve(testImage, activate, symbol) == NULL);
        deckOxygenMenu = true;
        assert(DeckUSBResolve(testImage, issue, NULL) == NULL);
        assert(DeckUSBResolve("/other/Library.dylib", issue, symbol) == symbol);
        assert(DeckUSBResolve(testImage, issue, symbol) == (void *)DeckDeclineIssuance);
        assert(DeckUSBResolve(testImage, check, symbol) == DeckUSBExport(check));
        assert(DeckUSBResolve(testImage, activate, symbol) == DeckUSBExport(activate));
        deckOxygenMenu = false;
        deckUSBImage = nil;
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
