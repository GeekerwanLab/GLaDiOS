#import <Foundation/Foundation.h>
#include <stdio.h>

// Only the development host has a USB resource provider.
#if !IDECK_RELEASE
BOOL DeckStartPacks(NSArray *records, NSString *root, NSString *documents, NSString *source, FILE *log);
void DeckFinishPacks(void);
#endif
void DeckPackStream(FILE *stream);
void *DeckPackImport(const char *name);
bool DeckPackMap(int fd, off_t offset, size_t size, int protection, int flags);
