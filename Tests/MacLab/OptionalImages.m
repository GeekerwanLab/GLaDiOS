// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Synthetic load commands only. The test never executes the fixture.
#import <Foundation/Foundation.h>
#include <assert.h>
#include "DeckOptionalDylib.h"

extern CFDictionaryRef DeckMacInspect(const char *program);

static NSArray *libraries(NSString *directory, NSString *program) {
    NSString *path = [directory stringByAppendingPathComponent:program];
    NSDictionary *result = CFBridgingRelease(DeckMacInspect(path.fileSystemRepresentation));
    return result[@"libraries"];
}

static void testOrdinals(void) {
    static GuestImage image;
    image.dylibs[0] = "@rpath/libRequired.dylib";
    image.dylibs[1] = "@rpath/libOptional.dylib";
    image.dylibs[2] = "/vendor/audio/libAudio.dylib";
    image.dylibs[3] = "/usr/lib/libSystem.B.dylib";
    image.dylibs[4] = "/System/Library/Frameworks/Core.framework/Core";
    image.dylibs[5] = "@rpath/../libWrong.dylib";
    image.dylibs[6] = "libNameOnly.dylib";
    image.dylibs[7] = "@rpath/Optional.framework/Optional";
    image.dylibs[8] = "/vendor/libPlugin.dylib.tmp";
    image.dylib_count = 9;
    for (size_t i = 1; i < image.dylib_count; ++i) image.dylib_weak[i] = true;
    int missing, present;
    void *hosts[] = { &missing, &missing, &present, &missing, &missing,
                      &missing, &missing, &missing, &missing };
    for (size_t i = 0; i < image.dylib_count; ++i) {
        assert(DeckOptionalDylib(&image, i) == (i == 1 || i == 2));
        assert(DeckAbsentDylib(&image, hosts, &missing, (int)i + 1) == (i == 1));
    }
    assert(!DeckOptionalDylib(NULL, 0));
    assert(!DeckOptionalDylib(&image, image.dylib_count));
    assert(!DeckAbsentDylib(&image, NULL, &missing, 2));
    assert(!DeckAbsentDylib(&image, hosts, NULL, 2));
    for (int ordinal = -3; ordinal <= 0; ++ordinal)
        assert(!DeckAbsentDylib(&image, hosts, &missing, ordinal));
    assert(!DeckAbsentDylib(&image, hosts, &missing, 10));
    hosts[1] = NULL;
    assert(!DeckAbsentDylib(&image, hosts, NULL, 2));
    assert(!DeckAbsentDylib(&image, hosts, &missing, 2));
}

int main(void) {
    @autoreleasepool {
        testOrdinals();
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [fm.currentDirectoryPath stringByAppendingPathComponent:@"Optional.app/Contents"];
        NSString *exec = [root stringByAppendingPathComponent:@"MacOS"];
        NSString *libs = [root stringByAppendingPathComponent:@"Frameworks"];
        NSString *codec = [libs stringByAppendingPathComponent:@"libCodec.dylib"];
        NSString *parent = [libs stringByAppendingPathComponent:@"libParent.dylib"];
        NSString *other = [fm.currentDirectoryPath stringByAppendingPathComponent:@"libOutside.dylib"];
        // A present library still contributes to verification, even when weak.
        assert([libraries(exec, @"Weak") isEqual:@[codec]]);
        assert([libraries(exec, @"Strong") isEqual:@[codec]]);
        assert(([libraries(exec, @"Nested") isEqual:@[parent, codec]]));
        // Never substitute an unrelated file at the same basename.
        assert([fm fileExistsAtPath:other]);
        assert([fm copyItemAtPath:other toPath:[exec stringByAppendingPathComponent:other.lastPathComponent] error:NULL]);
        assert([libraries(exec, @"Absolute") isEqual:@[]]);
        assert(!libraries(exec, @"AbsoluteStrong"));
        assert([fm removeItemAtPath:codec error:NULL]);
        assert([libraries(exec, @"Weak") isEqual:@[]]);
        assert([libraries(exec, @"Nested") isEqual:@[parent]]);
        assert(!libraries(exec, @"Strong"));
        assert(!libraries(exec, @"Mixed"));
        // An invalid library that is present must still fail inspection.
        assert([@"Invalid" writeToFile:codec atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        assert(!libraries(exec, @"Weak"));
        assert(!libraries(exec, @"Nested"));
        puts("PASS: optional Mach-O libraries, dependency order and mandatory library refusal");
    }
    return 0;
}
