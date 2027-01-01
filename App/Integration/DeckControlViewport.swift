// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.

import UIKit

/// A game can request landscape without the device moving. Its transparent
/// controls window must follow the app window, including during a cold launch
/// from a shortcut. The Metal drawable and any external TV have their own sizes.
@MainActor final class DeckControlViewport {
    private weak var game: UIWindow?
    private var pending = false

    func follow(_ source: UIWindow, overlay: UIWindow) {
        guard source !== overlay, let scene = source.windowScene,
              scene === overlay.windowScene else { return }
        game = source
        check(overlay)
    }

    // UIKit can lay out either window first. Resolve the size again on the
    // main queue, outside both layout passes, and coalesce transition updates.
    func check(_ overlay: UIWindow) {
        guard !pending, let game, target(for: overlay, game: game) != nil else { return }
        pending = true
        DispatchQueue.main.async { [weak self, weak overlay] in
            guard let self else { return }
            defer { self.pending = false }
            guard let overlay, let game = self.game,
                  let frame = self.target(for: overlay, game: game) else { return }
            UIView.performWithoutAnimation {
                if overlay.frame != frame { overlay.frame = frame }
                if let root = overlay.rootViewController?.viewIfLoaded,
                   root.transform.isIdentity, root.frame != overlay.bounds {
                    root.frame = overlay.bounds
                }
                overlay.setNeedsLayout()
            }
        }
    }

    private func target(for overlay: UIWindow, game: UIWindow) -> CGRect? {
        guard let scene = game.windowScene, scene === overlay.windowScene,
              !game.isHidden, !overlay.isHidden, let host = overlay.rootViewController,
              game.bounds.width > 0, game.bounds.height > 0 else { return nil }
        let frame = CGRect(origin: scene.coordinateSpace.bounds.origin, size: game.bounds.size)
        if overlay.frame != frame { return frame }
        guard let root = host.viewIfLoaded, root.transform.isIdentity,
              root.frame != overlay.bounds else { return nil }
        return frame
    }
}
