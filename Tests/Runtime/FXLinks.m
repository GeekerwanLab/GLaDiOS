// Local compatibility test. No device files or registry are used.
#import <Foundation/Foundation.h>
#import <sys/stat.h>
#import <unistd.h>
static unsigned preparations;
__attribute__((visibility("hidden"))) void ideck_fx_prepare_receipts(void){ preparations++; }
static void enter(NSString *bundlePath, NSString *sys32Dir, BOOL use_arm64ec, const char *route, BOOL dock){
    NSFileManager *fm=NSFileManager.defaultManager;
    unsigned before=preparations;
    if (route) setenv("BCD_FX_PATH",route,1); else unsetenv("BCD_FX_PATH");
    if (dock) setenv("MADEIRA_DOCK_SESSION","1",1); else unsetenv("MADEIRA_DOCK_SESSION");
#include "LinkSection.h"
    assert(preparations==before+1);
}
static void checkLinks(NSArray<NSString *> *files, NSString *target){
    NSFileManager *m=NSFileManager.defaultManager;
    for (NSString *file in files) {
        NSString *link=[m destinationOfSymbolicLinkAtPath:file error:nil];
        if(target) assert([link isEqualToString:target] && [m fileExistsAtPath:file]);
        else assert(!link && ![m fileExistsAtPath:file]);
    }
}
static void run(NSString *root){
    NSString *prefix=[root stringByAppendingPathComponent:@"system32"];
    NSString *bundle=[root stringByAppendingPathComponent:@"Madeira.app"];
    NSString *fx=[bundle stringByAppendingPathComponent:@"BCDMetalFX"];
    NSFileManager *m=NSFileManager.defaultManager;
    NSString *mixed=[root stringByAppendingPathComponent:@"sysx64"];
    for(NSString *dir in @[prefix,fx,mixed])
        assert([m createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    NSData *test=[@"mock" dataUsingEncoding:NSUTF8StringEncoding];
    for(NSString *dll in @[@"nvngx.dll"])
        assert([test writeToFile:[fx stringByAppendingPathComponent:dll] atomically:YES]);
    NSString *n=[prefix stringByAppendingPathComponent:@"nvngx.dll"];
    NSString *n2=[prefix stringByAppendingPathComponent:@"_nvngx.dll"];
    NSString *m1=[mixed stringByAppendingPathComponent:@"nvngx.dll"];
    NSString *m2=[mixed stringByAppendingPathComponent:@"_nvngx.dll"];
    unsetenv("NVIDIA_WINE_DLL_DIR");
    enter(bundle,prefix,NO,"ngx",NO);
    assert(!getenv("NVIDIA_WINE_DLL_DIR"));
    assert(![m fileExistsAtPath:m1] && ![m fileExistsAtPath:m2]);
    assert(![m fileExistsAtPath:n] && ![m fileExistsAtPath:n2]);
    enter(bundle,prefix,NO,"ngx",YES);
    assert(!strcmp(getenv("NVIDIA_WINE_DLL_DIR"),prefix.fileSystemRepresentation));
    assert([m fileExistsAtPath:n] && [m fileExistsAtPath:n2]);
    assert([m fileExistsAtPath:m1] && [m fileExistsAtPath:m2]);
    enter(bundle,prefix,YES,"ngx",NO);
    assert([m fileExistsAtPath:n] && [m fileExistsAtPath:n2]);
    enter(bundle,prefix,YES,"native",NO);
    assert(!getenv("NVIDIA_WINE_DLL_DIR"));
    assert(![m fileExistsAtPath:n] && ![m fileExistsAtPath:n2]);
    assert(![m fileExistsAtPath:m1] && ![m fileExistsAtPath:m2]);
    NSString *xe=[prefix stringByAppendingPathComponent:@"libxess.dll"];
    NSString *xe64=[mixed stringByAppendingPathComponent:@"libxess.dll"];
    NSString *source=[fx stringByAppendingPathComponent:@"libxess.dll"];
    NSString *ngx=[fx stringByAppendingPathComponent:@"nvngx.dll"];
    NSArray *ngLinks=@[n,n2,m1,m2], *xeLinks=@[xe,xe64];
    // An absent second provider does not disable the first.
    enter(bundle,prefix,YES,"dual",NO);
    checkLinks(ngLinks,ngx);
    checkLinks(xeLinks,nil);
    assert([test writeToFile:source atomically:YES]);
    enter(bundle,prefix,NO,"dual",NO);
    checkLinks(ngLinks,nil);
    checkLinks(xeLinks,nil);
    assert(!getenv("NVIDIA_WINE_DLL_DIR"));
    enter(bundle,prefix,NO,"dual",YES);
    checkLinks(ngLinks,ngx);
    checkLinks(xeLinks,source);
    assert(!strcmp(getenv("NVIDIA_WINE_DLL_DIR"),prefix.fileSystemRepresentation));
    enter(bundle,prefix,YES,"xess",NO);
    checkLinks(ngLinks,nil);
    checkLinks(xeLinks,source);
    assert(!getenv("NVIDIA_WINE_DLL_DIR"));
    enter(bundle,prefix,YES,"dual",NO);
    checkLinks(ngLinks,ngx);
    checkLinks(xeLinks,source);
    assert([m removeItemAtPath:ngx error:nil]);
    enter(bundle,prefix,YES,"dual",NO);
    checkLinks(ngLinks,nil);
    checkLinks(xeLinks,source);
    assert(!getenv("NVIDIA_WINE_DLL_DIR"));
    assert([test writeToFile:ngx atomically:YES]);
    enter(bundle,prefix,YES,"ngx",NO);
    checkLinks(ngLinks,ngx);
    checkLinks(xeLinks,nil);
    enter(bundle,prefix,YES,NULL,NO);
    checkLinks(ngLinks,nil);
    checkLinks(xeLinks,nil);
    assert(!getenv("NVIDIA_WINE_DLL_DIR"));
    assert([m createSymbolicLinkAtPath:m1 withDestinationPath:@"user-owned.dll" error:nil]);
    assert([m createSymbolicLinkAtPath:m2 withDestinationPath:@"/old/Madeira.app/BCDMetalFX/nvngx.dll" error:nil]);
    assert([test writeToFile:n atomically:YES]);
    enter(bundle,prefix,YES,"ngx",NO);
    assert([[m destinationOfSymbolicLinkAtPath:m1 error:nil] isEqualToString:@"user-owned.dll"]);
    assert([test isEqual:[NSData dataWithContentsOfFile:m2]]);
    assert(!getenv("NVIDIA_WINE_DLL_DIR"));
    setenv("NVIDIA_WINE_DLL_DIR","caller",1);
    enter(bundle,prefix,YES,NULL,NO);
    assert(!strcmp(getenv("NVIDIA_WINE_DLL_DIR"),"caller"));
    assert([[m destinationOfSymbolicLinkAtPath:m1 error:nil] isEqualToString:@"user-owned.dll"]);
    assert(![m destinationOfSymbolicLinkAtPath:m2 error:nil]);
    assert([test isEqual:[NSData dataWithContentsOfFile:n]]);
    assert(![m destinationOfSymbolicLinkAtPath:n error:nil]);
    enter(bundle,prefix,NO,"xess",NO);
    assert(![m fileExistsAtPath:xe] && ![m fileExistsAtPath:xe64]);
    enter(bundle,prefix,NO,"xess",YES);
    for (NSString *file in @[xe,xe64])
        assert([[m destinationOfSymbolicLinkAtPath:file error:nil] isEqualToString:source]);
    assert([test isEqual:[NSData dataWithContentsOfFile:n]] && ![m fileExistsAtPath:n2]);
    enter(bundle,prefix,YES,"ngx",NO);
    assert(![m fileExistsAtPath:xe] && ![m fileExistsAtPath:xe64]);
    assert([test writeToFile:xe atomically:YES]);
    assert([m createSymbolicLinkAtPath:xe64 withDestinationPath:@"/old/Madeira.app/BCDMetalFX/libxess.dll" error:nil]);
    enter(bundle,prefix,YES,"xess",NO);
    assert(![m destinationOfSymbolicLinkAtPath:xe error:nil] && [test isEqual:[NSData dataWithContentsOfFile:xe]]);
    assert([[m destinationOfSymbolicLinkAtPath:xe64 error:nil] isEqualToString:source]);
    enter(bundle,prefix,YES,"dual",NO);
    checkLinks(@[n2,m2],ngx);
    checkLinks(@[xe64],source);
    assert(![m destinationOfSymbolicLinkAtPath:n error:nil] && [test isEqual:[NSData dataWithContentsOfFile:n]]);
    assert(![m destinationOfSymbolicLinkAtPath:xe error:nil] && [test isEqual:[NSData dataWithContentsOfFile:xe]]);
    assert([[m destinationOfSymbolicLinkAtPath:m1 error:nil] isEqualToString:@"user-owned.dll"]);
    enter(bundle,prefix,YES,"native",NO);
    checkLinks(@[n2,m2,xe64],nil);
    assert([m fileExistsAtPath:xe] && ![m fileExistsAtPath:xe64]);
    assert(!strcmp(getenv("NVIDIA_WINE_DLL_DIR"),"caller"));
}
int main(void) {
    @autoreleasepool {
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        @try {run(dir);}
        @finally { [NSFileManager.defaultManager removeItemAtPath:dir error:nil]; }
        puts("PASS: standalone, Steam child, dual providers, session changes and owner files");
    }
    return 0;
}
