// Preserve the macOS view hierarchy while WebKit runs in its normal iOS
// sandbox. Use the guest's own configuration, request and delegate.
#import "Controls.h"
#import <WebKit/WebKit.h>

@interface DeckMacWebView : AKNativeView
@end

@implementation DeckMacWebView {
    WKWebView *_web;
}
- (instancetype)initWithFrame:(NSRect)frame configuration:(WKWebViewConfiguration *)configuration {
    if ((self = [super initWithFrame:frame])) {
        _web = [[WKWebView alloc] initWithFrame:(CGRect){CGPointZero, frame.size} configuration:configuration];
        _web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    }
    return self;
}
- (instancetype)initWithFrame:(NSRect)frame {
    return [self initWithFrame:frame configuration:[WKWebViewConfiguration new]];
}
- (UIView *)ak_createNative { return _web; }
- (WKWebViewConfiguration *)configuration { return _web.configuration; }
- (void)setNavigationDelegate:(id<WKNavigationDelegate>)delegate { _web.navigationDelegate = delegate; }
- (id<WKNavigationDelegate>)navigationDelegate { return _web.navigationDelegate; }
- (void)setUIDelegate:(id<WKUIDelegate>)delegate { _web.UIDelegate = delegate; }
- (id<WKUIDelegate>)UIDelegate { return _web.UIDelegate; }
- (void)setDrawsBackground:(BOOL)draw {
    _web.opaque = draw;
    _web.backgroundColor = draw ? nil : UIColor.clearColor;
    _web.scrollView.backgroundColor = _web.backgroundColor;
}
- (WKNavigation *)loadRequest:(NSURLRequest *)request { return [_web loadRequest:request]; }
- (WKNavigation *)reload { return [_web reload]; }
- (void)stopLoading { [_web stopLoading]; }
- (BOOL)isLoading { return _web.isLoading; }
- (NSURL *)URL { return _web.URL; }
- (void)evaluateJavaScript:(NSString *)script completionHandler:(void (^)(id, NSError *))handler {
    [_web evaluateJavaScript:script completionHandler:handler];
}
@end
