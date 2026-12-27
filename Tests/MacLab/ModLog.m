// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#include <assert.h>
#include "DeckModLog.inc"

static NSString *program = @"/fixture/Contents/MacOS/Sultan's Game";
static NSString *image = @"/fixture/Contents/Frameworks/GameAssembly.dylib";

int main(void) {
    @autoreleasepool {
        NSString *home = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSFileManager *files = NSFileManager.defaultManager;
        NSString *library = [home stringByAppendingPathComponent:@"Library"];
        assert([files createDirectoryAtPath:library withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSDictionary *verified = @{program:@"verified", image:@"verified"};
        NSString *company = [home stringByAppendingPathComponent:@"DoubleCross"];
        NSString *title = [company stringByAppendingPathComponent:@"SultansGame"];
        NSString *logs = [title stringByAppendingPathComponent:@"ModLog"];
        NSString *file = [logs stringByAppendingPathComponent:@"today.log"];
        NSString *dest = [library stringByAppendingPathComponent:@"Logs/GLaDiOS/3117820/ModLog/today.log"];
        const char *source = image.fileSystemRepresentation;
        const char *path = file.fileSystemRepresentation;
        DeckConfigureModLog(1,program,verified,home);
        assert(DeckModLogImport(source,"open",open) == (void *)open);
        DeckConfigureModLog(3117820,program,@{program:@"verified"},home);
        assert(DeckModLogImport(source,"open",open) == (void *)open);
        DeckConfigureModLog(3117820,program,verified,home);
        assert(DeckModLogImport("Other.dylib","open",open) == (void *)open);
        assert(!DeckModLogImport(source,"open",NULL));
        assert(DeckModLogImport(source,"rename",rename) == (void *)rename);
        assert(DeckModLogImport(source,"open",open) == DeckLogOpen);
        assert(DeckModLogImport(source,"mkdir",mkdir) == DeckLogMkdir);
        assert(DeckModLogImport(source,"stat",stat) == DeckLogStat);
        assert(DeckModLogImport(source,"lstat",lstat) == DeckLogLstat);
        assert(DeckModLogImport(source,"access",access) == DeckLogAccess);
        struct stat info;
        assert(DeckLogStat(path,&info) && errno==ENOENT);
        for (NSString *dir in @[company,title,logs]) {
            assert(!DeckLogMkdir(dir.fileSystemRepresentation,0755));
            assert(DeckLogMkdir(dir.fileSystemRepresentation,0755) && errno==EEXIST);
            assert(!DeckLogStat(dir.fileSystemRepresentation,&info) && S_ISDIR(info.st_mode));
            assert(!DeckLogAccess(dir.fileSystemRepresentation,F_OK));
        }
        assert(![files fileExistsAtPath:company]);
        int fd = DeckLogOpen(path,O_CREAT|O_EXCL|O_WRONLY,0644);
        assert(fd>=0 && write(fd,"ok",2)==2 && !close(fd));
        assert(!DeckLogLstat(path,&info) && S_ISREG(info.st_mode) && info.st_size==2);
        assert(!(info.st_mode & 077));
        fd = DeckLogOpen(path,O_RDWR|O_TRUNC);
        assert(fd>=0 && !(fcntl(fd,F_GETFL)&O_NONBLOCK));
        assert(!fstat(fd,&info) && !info.st_size && !close(fd));
        fd = DeckLogOpen(path,O_WRONLY|O_APPEND|O_NONBLOCK);
        assert(fd>=0 && (fcntl(fd,F_GETFL)&O_NONBLOCK));
        assert(write(fd,"ok",2)==2 && !close(fd));
        assert(!DeckLogAccess(path,F_OK));
        assert([files fileExistsAtPath:dest]);
        for (NSString *other in @[@"DoubleCross/Other/ModLog/test.log",
            @"DoubleCross/Sultan's Game/ModLog/test.log", @"DoubleCross/SultansGame.bak/ModLog/test.log",
            @"DoubleCross/SultansGame/ModLog.bak/x.log", @"DoubleCross/SultansGame/ModLog/../test.log",
            @"DoubleCross/SultansGame/ModLog/nested/test.log", @"DoubleCross/SultansGame/ModLog/save.dat",
            @"DoubleCross/SultansGame/ModLog/.hidden.log", @"DoubleCross/SultansGame/settings.json",
            @"DoubleCross/SultansGame/Saves/slot1.log", @"DoubleCross2/SultansGame/ModLog/one.log"]) {
            NSString *candidate = [home stringByAppendingPathComponent:other];
            assert(!DeckLogTarget(candidate.fileSystemRepresentation).level);
        }
        NSString *control = [library stringByAppendingPathComponent:@"unrelated.log"];
        fd = DeckLogOpen(control.fileSystemRepresentation,O_CREAT|O_WRONLY,0600);
        assert(fd>=0 && write(fd,"safe",4)==4 && !close(fd));
        assert(!unlink(dest.fileSystemRepresentation));
        assert(!link(control.fileSystemRepresentation,dest.fileSystemRepresentation));
        assert(DeckLogOpen(path,O_WRONLY|O_TRUNC)<0);
        assert(DeckLogOpen(path,O_WRONLY|O_APPEND)<0);
        assert(!DeckLogStat(control.fileSystemRepresentation,&info) && info.st_size==4);
        assert(!unlink(dest.fileSystemRepresentation));
        assert(!mkfifo(dest.fileSystemRepresentation,0600));
        assert(DeckLogOpen(path,O_RDONLY)<0);
        assert(!unlink(dest.fileSystemRepresentation));
        assert(!symlink(control.fileSystemRepresentation,dest.fileSystemRepresentation));
        assert(DeckLogOpen(path,O_WRONLY|O_TRUNC)<0);
        assert(!DeckLogStat(control.fileSystemRepresentation,&info) && info.st_size==4);
        assert([files removeItemAtPath:dest.stringByDeletingLastPathComponent error:NULL]);
        assert(!symlink(library.fileSystemRepresentation,dest.stringByDeletingLastPathComponent.fileSystemRepresentation));
        assert(DeckLogOpen(path,O_CREAT|O_WRONLY,0600)<0);
        assert(![files fileExistsAtPath:[library stringByAppendingPathComponent:@"today.log"]]);
        assert(!mkdir(company.fileSystemRepresentation,0700));
        DeckConfigureModLog(3117820,program,verified,home);
        assert(!DeckLogTarget(path).level);
        assert([files removeItemAtPath:home error:NULL]);
        puts("PASS: game-local mod logs, independent settings, original directories and links");
    }
    return 0;
}
