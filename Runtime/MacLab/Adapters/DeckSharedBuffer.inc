// Some iOS buffer classes implement didModifyRange: but abort if called.
// CPU writes to Shared storage are already visible to Metal at submission.
// Leave all other storage modes and the original buffer class hierarchy alone.
extern void DeckTrackTexelBufferClass(Class cls);
static char deckRangeInstalled;
typedef void (*DeckBufferRange)(id, SEL, NSRange);
static void allowModifiedRange(id<MTLBuffer> buffer) {
    if (!buffer || buffer.storageMode != MTLStorageModeShared) return;
    Class cls = object_getClass(buffer);
    if (objc_getAssociatedObject(cls, &deckRangeInstalled)) return;
    @synchronized(cls) {
        if (objc_getAssociatedObject(cls, &deckRangeInstalled)) return;
        DeckTrackTexelBufferClass(cls);
        SEL sel = NSSelectorFromString(@"didModifyRange:");
        Method method = class_getInstanceMethod(cls, sel);
        DeckBufferRange original = method ? (DeckBufferRange)method_getImplementation(method) : NULL;
        IMP replacement = imp_implementationWithBlock(^(id<MTLBuffer> resource, NSRange range) {
            if (resource.storageMode == MTLStorageModeShared) {
                if (range.location > resource.length || range.length > resource.length - range.location)
                    AKLog(@"Metal: invalid shared buffer write range");
                return;
            }
            if (original) original(resource, sel, range);
            else [(NSObject *)resource doesNotRecognizeSelector:sel];
        });
        class_replaceMethod(cls, sel, replacement, method ? method_getTypeEncoding(method) : "v@:{_NSRange=QQ}");
        objc_setAssociatedObject(cls, &deckRangeInstalled, @YES, OBJC_ASSOCIATION_RETAIN);
    }
}
