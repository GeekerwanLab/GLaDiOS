// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import UIKit

@MainActor enum DeckPictureHost {
    /// The virtual keyboard and the controls editor can temporarily become
    /// key. Always tell the compositor which window actually owns the game.
    static func place(_ host: UIView, in window: UIWindow?, above input: UIView?) {
        guard let window else {
            host.removeFromSuperview()
            winios_set_picture_window(nil)
            return
        }
        if host.superview !== window {
            host.removeFromSuperview()
            // Steam may have installed the desktop in this window already.
            // Place the opaque Metal view just above the input view's root
            // so the desktop stays visible, even when no reparent is needed.
            var root = input?.window === window ? input : window.rootViewController?.viewIfLoaded
            while let parent = root?.superview, parent !== window { root = parent }
            if let root, root.superview === window {
                window.insertSubview(host, aboveSubview: root)
            } else {
                window.addSubview(host)
            }
        }
        winios_set_picture_window(Unmanaged.passUnretained(window).toOpaque())
    }
}
#endif
