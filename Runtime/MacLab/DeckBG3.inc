#import "DeckPacks.h"
static NSString *const mainPath = @"Baldur's Gate 3.app/Contents/MacOS/Baldur's Gate 3";
static NSString *const gameFolder = @"Baldurs Gate 3";
static NSString *const title = @"博德之门 3";
static NSString *const englishTitle = @"Baldur's Gate 3";
static const char *profile = "baldurs-gate-3";

// USB file copying does not carry framework symlinks reliably. Reconstruct
// only sealed in-bundle aliases from a signed profile, never an absolute path.
static BOOL linkFrameworks(NSDictionary *links) {
    NSString *base = [gameRoot stringByAppendingPathComponent:@"Baldur's Gate 3.app/Contents/Frameworks"];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (int pass = 0; pass < 2; pass++) {
        for (NSString *key in links) {
            NSString *target = links[key];
            BOOL current = [key hasSuffix:@"/Versions/Current"];
            if (current != (pass == 0)) continue;
            if (key.isAbsolutePath || [key.pathComponents containsObject:@".."] ||
                target.isAbsolutePath || [target.pathComponents containsObject:@".."]) return NO;
            NSString *path = [gameRoot stringByAppendingPathComponent:key];
            NSString *parent = path.stringByDeletingLastPathComponent;
            NSString *library = current ? parent.stringByDeletingLastPathComponent : parent;
            if (![library.pathExtension isEqual:@"framework"] ||
                ![library.stringByDeletingLastPathComponent isEqual:base] ||
                ![parent.stringByResolvingSymlinksInPath isEqual:parent]) return NO;
            NSString *expected = current ? @"A" : [@"Versions/Current" stringByAppendingPathComponent:key.lastPathComponent];
            if (![target isEqual:expected]) return NO;
            NSString *destination = [parent stringByAppendingPathComponent:target];
            NSString *actual = destination.stringByResolvingSymlinksInPath;
            NSString *canonical = [library stringByAppendingPathComponent:@"Versions/A"];
            if (!current) canonical = [canonical stringByAppendingPathComponent:key.lastPathComponent];
            if (![actual isEqual:canonical] || ![fm fileExistsAtPath:canonical]) return NO;
            if (symlink(target.fileSystemRepresentation, path.fileSystemRepresentation) && errno != EEXIST)
                return NO;
            if (![[fm destinationOfSymbolicLinkAtPath:path error:NULL] isEqual:expected] ||
                ![path.stringByResolvingSymlinksInPath isEqual:canonical]) return NO;
        }
    }
    return YES;
}

static BOOL prepareBG3(NSString *expectedHash, NSString *source, BOOL play) {
    NSString *path = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Guest/BG3.json"];
    if (![sha256File(path) isEqual:expectedHash]) return NO;
    NSData *bytes = [NSData dataWithContentsOfFile:path];
    NSDictionary *index = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:NULL];
    NSDictionary *links = index[@"links"];
    NSArray *records = index[@"packs"];
    if (![links isKindOfClass:NSDictionary.class] || ![records isKindOfClass:NSArray.class] ||
        !linkFrameworks(links)) return NO;
    fprintf(report, "[deck] BG3 linked=%lu on-demand=%lu memory=%s\n",
            (unsigned long)links.count, (unsigned long)records.count,
            [index[@"standard"] boolValue] ? "standard" : "extended");
    return !play || !records.count || DeckStartPacks(records, gameRoot, documents, source, report);
}
