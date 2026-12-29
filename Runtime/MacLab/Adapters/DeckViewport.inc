// SPDX-License-Identifier: GPL-3.0-only
// UIView converts touches through this transform. No separate, rounded
// coordinate mapping for the cursor, NSWindow, or mouse click targets.
// A desktop UI can hit-test against its previous rendered frame. On direct
// touch, allow the game to observe the new pointer before pressing. Desktop
// mice, relative input and the controller continue to deliver immediately.
- (void)deckClearPendingPress {
    [_deckPressTimer invalidate];
    _deckPressTimer = nil;
}

- (void)deckPressNow {
    if (!_deckPressTimer) return;
    [self deckClearPendingPress];
    // Pointer lock or a modal can take over during the hover interval.
    if (!_deckFinger || _pressedLeft || _pressedRight || ![self deckCanPoint] ||
        !CGPointEqualToPoint(_last, _deckPressAt)) {
        _deckFinger = nil;
        return;
    }
    [self postMouse:NSEventTypeLeftMouseDown at:_deckPressAt button:0];
}

- (BOOL)deckCanPoint {
    return !_deckControllerActive && self.window.isKeyWindow && self.nsWindow &&
        !AKMouseIsCaptured() && ![self usesRelativeMouse] && !DeckModalTouch(self.nsWindow);
}

- (BOOL)deckSchedulePress:(UITouch *)touch {
    if (touch.type != UITouchTypeDirect || _deckFinger != touch || _deckControllerActive ||
        _pressedLeft || _pressedRight || ![self deckCanPoint]) return NO;
    Class<DeckSessionBridge> session = (Class)NSClassFromString(@"DeckMacSession");
    if (![session respondsToSelector:@selector(separatesTouchHover)] || ![session separatesTouchHover]) return NO;
    [self deckClearPendingPress];
    _deckPressAt = _last;
    __weak typeof(self) weakSelf = self;
    _deckPressTimer = [NSTimer timerWithTimeInterval:0.038 repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) view = weakSelf;
        if (view && view->_deckPressTimer == timer) [view deckPressNow];
    }];
    [NSRunLoop.mainRunLoop addTimer:_deckPressTimer forMode:NSRunLoopCommonModes];
    return YES;
}

- (void)deckControllerActive:(BOOL)active {
    _deckControllerActive = active;
    if (active) [self deckClearPendingPress];
    if (!active || !_deckFinger) return;
    // A finger may have begun a guest drag before the overlay was shown.
    // Release only its button, never an external mouse or a trigger.
    _deckFinger = nil;
    if (_pressedLeft) [self postMouse:NSEventTypeLeftMouseUp at:_last button:0];
}

- (BOOL)deckConsumesContact:(NSSet<UITouch *> *)touches {
    UITouch *touch = touches.anyObject;
    if (touch.type != UITouchTypeDirect && touch.type != UITouchTypePencil) return NO;
    if (_deckControllerActive) return YES;
    if (touch.phase == UITouchPhaseBegan) {
        if (_pressedLeft || _deckFinger) return YES;
        _deckFinger = touch;
        return NO;
    }
    if (_deckFinger != touch) return YES;
    if (_deckPressTimer) {
        if (touch.phase == UITouchPhaseCancelled) {
            [self deckClearPendingPress];
            _deckFinger = nil;
            return YES;
        }
        if (touch.phase == UITouchPhaseMoved || touch.phase == UITouchPhaseEnded) {
            [self deckPressNow];
            if (_deckFinger != touch) return YES;
        }
    }
    if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled) _deckFinger = nil;
    return NO;
}

// Offer the normal macOS quit request only to a responsive game that can
// accept, defer or veto it. Never close a window or force a process exit.
- (BOOL)deckCanRequestQuit {
    return self.window.isKeyWindow && self.nsWindow && !DeckModalTouch(self.nsWindow) &&
        [NSApp.delegate respondsToSelector:@selector(applicationShouldTerminate:)];
}

- (void)deckRequestQuit {
    if (![self deckCanRequestQuit]) return;
    // Leave the SwiftUI button callback before the guest processes events.
    [self performSelector:@selector(deckSendQuit) withObject:nil afterDelay:0
                  inModes:@[NSRunLoopCommonModes]];
}

- (void)deckSendQuit {
    if ([self deckCanRequestQuit]) [NSApp terminate:nil];
}

- (void)layoutTouchControlsIn:(UIView *)parent {
    if (parent == self || CGRectIsEmpty(parent.bounds)) return;
    double w, h;
    if (!AKScreenGameSize(&w, &h)) return;
    CGRect area = parent.bounds;
    CGFloat scale = MIN(CGRectGetWidth(area) / w, CGRectGetHeight(area) / h);
    CGRect bounds = CGRectMake(0, 0, w, h);
    CGPoint center = CGPointMake(CGRectGetMidX(area), CGRectGetMidY(area));
    CGAffineTransform transform = CGAffineTransformMakeScale(scale, scale);
    if (CGRectEqualToRect(self.bounds, bounds) && CGPointEqualToPoint(self.center, center) &&
        CGAffineTransformEqualToTransform(self.transform, transform)) return;
    self.bounds = bounds;
    self.center = center;
    self.transform = transform;
    AKLog(@"GLaDiOS display %.0fx%.0f in %.0fx%.0f scale=%.5f", w, h, area.size.width, area.size.height, scale);
}
