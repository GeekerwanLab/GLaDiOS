// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>

// A non-shared item. Never access a system pasteboard or other apps.
@interface NSPasteboardItem : NSObject
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSData *> *values;
@property(nonatomic, strong) NSMutableArray<NSString *> *typeOrder;
@end
@implementation NSPasteboardItem
- (instancetype)init {
    if ((self = [super init])) {
        _values = [NSMutableDictionary new];
        _typeOrder = [NSMutableArray new];
    }
    return self;
}
- (BOOL)setData:(NSData *)data forType:(NSString *)type {
    if (!type.length || !data) return NO;
    @synchronized (self) {
        if (!self.values[type]) [self.typeOrder addObject:[type copy]];
        self.values[type] = [data copy];
    }
    return YES;
}
- (NSData *)dataForType:(NSString *)type {
    if (!type.length) return nil;
    @synchronized (self) { return self.values[type]; }
}
- (BOOL)setString:(NSString *)value forType:(NSString *)type {
    return [self setData:[value dataUsingEncoding:NSUTF8StringEncoding] forType:type];
}
- (NSString *)stringForType:(NSString *)type {
    NSData *data = [self dataForType:type];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}
- (NSString *)availableTypeFromArray:(NSArray<NSString *> *)types {
    @synchronized (self) {
        for (NSString *type in types) if (self.values[type]) return type;
        return nil;
    }
}
- (NSArray<NSString *> *)types {
    @synchronized (self) { return self.typeOrder.copy; }
}
@end
