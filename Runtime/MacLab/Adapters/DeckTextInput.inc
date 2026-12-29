// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// The guest owns its input context. UIKit continues to deliver the
// keyboard events, so this object must neither consume nor replay them.
@protocol DeckMarkedTextClient <NSObject>
- (NSArray<NSString *> *)validAttributesForMarkedText;
@end

@interface NSTextInputContext : NSObject
@property(nonatomic, weak, readonly) id client;
@property(nonatomic) BOOL acceptsGlyphInfo;
@property(nonatomic, copy) NSArray<NSString *> *allowedInputSourceLocales;
@end

@implementation NSTextInputContext
static __weak NSTextInputContext *activeContext;

- (instancetype)initWithClient:(id<DeckMarkedTextClient>)client {
    if (!client) return nil;
    if ((self = [super init])) {
        _client = client;
        if ([client respondsToSelector:@selector(validAttributesForMarkedText)]) {
            _acceptsGlyphInfo = [[client validAttributesForMarkedText] containsObject:@"NSGlyphInfo"];
        }
    }
    return self;
}

+ (instancetype)currentInputContext {
    @synchronized (NSTextInputContext.class) {
        NSTextInputContext *current = activeContext;
        return current.client ? current : nil;
    }
}
- (void)activate {
    @synchronized (NSTextInputContext.class) {
        if (self.client) activeContext = self;
    }
}
- (void)deactivate {
    @synchronized (NSTextInputContext.class) {
        if (activeContext == self) activeContext = nil;
    }
}

- (BOOL)handleEvent:(id)event { return NO; }
- (void)discardMarkedText {}
- (void)invalidateCharacterCoordinates {}
+ (NSArray *)keyboardInputSources { return @[]; }
- (NSArray *)keyboardInputSources { return @[]; }
- (NSString *)selectedKeyboardInputSource { return nil; }
- (void)setSelectedKeyboardInputSource:(NSString *)source {}
+ (NSString *)localizedNameForInputSource:(NSString *)source { return nil; }
@end
