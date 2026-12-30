// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// The menu and game share a key window. UIKit hit testing cannot intercept
// GameController callbacks. Each view stamps them on the mouse queue, before
// drawing, so neither opening nor closing a menu can replay pending input.
- (void)deckMouseAction:(dispatch_block_t)action queued:(BOOL)queued motion:(CGPoint)delta {
    unsigned epoch = _deckMouseEpoch;
    if (epoch & 1) return;
    if (!queued) {
        if (self.nsWindow) action();
        return;
    }
    BOOL moving = delta.x || delta.y;
    if (moving) [self rawMouseDrawnX:delta.x y:delta.y];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) view = weakSelf;
        if (!view) return;
        if (moving) {
            os_unfair_lock_lock(&view->_fastLock);
            if (view->_fastPending) view->_fastPending--;
            os_unfair_lock_unlock(&view->_fastLock);
        }
        // A nil event window can fall back to a different game's window.
        if (epoch == view->_deckMouseEpoch && view.nsWindow) action();
        else if (moving) [view positionCursor];
    });
}

- (void)deckReleaseMouse:(BOOL)deliver {
    unsigned held = (_deckRawButtons | _deckPointerButtons) & ~_deckMappedButtons;
    _deckRawButtons = _deckPointerButtons = 0;
    _deckPointers[0] = _deckPointers[1] = nil;
    for (unsigned button = 0; button < 2; button++) {
        if (!(held & (1u << button))) continue;
        BOOL *down = button ? &_pressedRight : &_pressedLeft;
        if (!*down) continue;
        if (!deliver || !self.window.isKeyWindow || !self.nsWindow) { *down = NO; continue; }
        [self postMouse:button ? NSEventTypeRightMouseUp : NSEventTypeLeftMouseUp at:_last button:button];
    }
}

- (void)deckPauseMouse:(BOOL)paused {
    if ((_deckMouseEpoch & 1) == paused) return;
    ++_deckMouseEpoch;
    [self deckReleaseMouse:YES];
    [self positionCursor];
    [self.window.rootViewController setNeedsUpdateOfPrefersPointerLocked];
}

// A release from an ignored mouse press must never end a fresh trigger
// or finger press after the menu has closed.
- (void)rawButton:(NSInteger)button pressed:(BOOL)pressed {
    if ((_deckMouseEpoch & 1) || !self.window.isKeyWindow || !self.nsWindow) return;
    if (button != 0 && button != 1) return;
    unsigned bit = 1u << button;
    BOOL down = button ? _pressedRight : _pressedLeft;
    if (pressed) {
        if (![self usesRelativeMouse] || (_deckPointerButtons & bit)) return;
        if (down && !(_deckMappedButtons & bit)) return;
        _deckRawButtons |= bit;
        if (down) return;
        [self postMouse:button ? NSEventTypeRightMouseDown : NSEventTypeLeftMouseDown at:_last button:button];
    } else if (_deckRawButtons & bit) {
        _deckRawButtons &= ~bit;
        if (down && !(_deckMappedButtons & bit))
            [self postMouse:button ? NSEventTypeRightMouseUp : NSEventTypeLeftMouseUp at:_last button:button];
    }
}

// UIKit may retain the original target of a trackpad drag across the menu.
- (BOOL)deckConsumesPointer:(UITouch *)touch {
    if (touch.type != UITouchTypeIndirectPointer) return NO;
    if (_deckMouseEpoch & 1) return YES;
    BOOL live = self.window.isKeyWindow && self.nsWindow;
    if (touch.phase == UITouchPhaseBegan) return !live;
    // A lock change may occur between down and up. Finish the contact
    // accepted by UIKit, even if new clicks now belong to the raw mouse.
    unsigned button = touch == _deckPointers[0] ? 0 : touch == _deckPointers[1] ? 1 : 2;
    if (button > 1) return YES;
    if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled) {
        _deckPointers[button] = nil;
        _deckPointerButtons &= ~(1u << button);
        if (_deckMappedButtons & (1u << button)) return YES;
        BOOL *down = button ? &_pressedRight : &_pressedLeft;
        if (!live) *down = NO;
        else if (*down) {
            CGPoint point = [self usesRelativeMouse] ? _last : [touch locationInView:self];
            [self postMouse:button ? NSEventTypeRightMouseUp : NSEventTypeLeftMouseUp at:point button:button];
        }
    } else if (touch.phase == UITouchPhaseMoved && live && ![self usesRelativeMouse]) {
        CGPoint point = [touch locationInView:self];
        if (!CGPointEqualToPoint(point, _last))
            [self postMouse:button ? NSEventTypeRightMouseDragged : NSEventTypeLeftMouseDragged at:point button:button];
    }
    return YES;
}

// GCMouse has one set of handlers. Constructing a background host must
// not steal them. Each new key window takes over the same device.
- (void)deckMouseFocus:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf deckMouseFocus:note]; });
        return;
    }
    if (note && note.object != self.window) return;
    BOOL active = ![note.name isEqual:UIWindowDidResignKeyNotification] &&
                  self.window.isKeyWindow && self.nsWindow;
    if (_deckMouseFocused == active) return;
    _deckMouseFocused = active;
    _deckMouseEpoch += 2; // Invalidate queued events without changing the pause bit.
    if (!active) {
        [self deckReleaseMouse:NO]; // A closing guest may already be retired.
        os_unfair_lock_lock(&_fastLock);
        _fastDraw = NO;
        os_unfair_lock_unlock(&_fastLock);
        return;
    }
    for (GCMouse *mouse in GCMouse.mice) [self installMouse:mouse];
    [self positionCursor];
}
