// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// A guest NSWindow subclass can send setAlphaValue: to super before its
// UIKit window exists. Keep the scalar independent of guest overrides and
// apply the latest value when the window is attached. UIKit stays on main.
static const char deckWindowAlphaKey;

- (CGFloat)alphaValue {
    NSNumber *alpha = objc_getAssociatedObject(self, &deckWindowAlphaKey);
    return alpha ? alpha.doubleValue : 1;
}
- (void)ak_applyWindowAlpha {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self ak_applyWindowAlpha]; });
        return;
    }
    if (!_uiWindow || _processExited) return;
    NSNumber *alpha = objc_getAssociatedObject(self, &deckWindowAlphaKey);
    if (alpha) _uiWindow.alpha = alpha.doubleValue;
}
- (void)setAlphaValue:(CGFloat)alpha {
    if (!isfinite(alpha)) return;
    objc_setAssociatedObject(self, &deckWindowAlphaKey, @(fmin(1, fmax(0, alpha))), OBJC_ASSOCIATION_RETAIN);
    [self ak_applyWindowAlpha];
}
