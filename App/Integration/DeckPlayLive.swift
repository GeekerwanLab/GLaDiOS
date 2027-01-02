// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import SwiftUI
import UIKit

/// One command surface, two input owners. In the library the front-end
/// keyboard has its own key window and must release modifier keys on close.
struct DeckPlayLive: View {
    let viewport: CGSize
    let insets: EdgeInsets
    let report: (CGRect) -> Void
    let menu: () -> Void
    @ObservedObject private var model = TouchControlsModel.shared
    @ObservedObject private var feel = BCDTouchFeelModel.shared
    @ObservedObject private var pointer = DeckPointerPreferences.shared
    @ObservedObject private var race = DeckRacePreferences.windows
    @ObservedObject private var fold = FoldTabletop.shared

    var body: some View {
        let live = BCDTouchLive.shared
        let area = fold.bottom ?? CGRect(origin: .zero, size: viewport)
        let visible = model.visible && (race.enabled || !feel.hidden)
        let obstacles = !visible ? [] : race.enabled
            ? DeckRaceLayout(area: area, viewport: viewport, insets: insets, tuning: race.tuning).obstacles(in: area)
            : DeckPlayLayout.controls(live.items, scale: model.sizeScale, area: area)
        DeckPlayBar(viewport: viewport, insets: insets, visible: visible,
                    showsLayouts: TouchControlsOverlay.showsLayoutMenu(model),
                    quickSwitch: race.enabled || (pointer.profile.style != .standard || pointer.profile.keepPad) && model.deckHasPad &&
                        (TouchMouseGate.override ?? TouchMouseGate.mode) != .off,
                    obstacles: obstacles,
                    report: report, keyboard: {
            if LibraryModel.shared.current == nil { MetalBackedView.toggleKeyboard() }
            else if LibraryKeyboard.window != nil { LibraryKeyboard.hide() }
            else { LibraryKeyboard.show() }
        }, toggleVisible: {
            // Auto-hide removes the controls but keeps the pad connected.
            // A tap on the bar never reaches the game's wake-up handler.
            if feel.hidden && !race.enabled {
                feel.gameTouched()
                if model.visible { return }
            }
            live.setVisible(!model.visible)
        }, layouts: {
            if LibraryModel.shared.current != nil { LibraryKeyboard.hide() }
            model.deckPicking = true
            live.beginPicking()
        }, edit: {
            if LibraryModel.shared.current != nil { LibraryKeyboard.hide() }
            if !model.visible { live.setVisible(true) }
            live.editControls()
        }, menu: menu)
        .avoidingTouchControls(pointer)
    }
}

extension DeckMenuHold {
    static func install(on surface: UIView) {
        install(on: surface, eligible: { _ in
            let library = LibraryModel.shared
            return library.current != nil && !library.deckBar.visible && !library.menu &&
                !library.launching && !library.desktopHome && !TouchControlsModel.shared.editing
        }, open: { LibraryModel.shared.showMenu() })
    }
}
#endif

#if !IDECK_PREVIEW || DECK_MAC_PREVIEW
import UIKit
/// Attached to the existing game view. No invisible SwiftUI button or input
/// window is left behind when the player hides the bar.
@MainActor final class DeckMenuHold: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    private var eligible: ((CGPoint) -> Bool)?
    private var open: (() -> Void)?

    static func install(on surface: UIView, delay: Bool = false,
                        eligible: @escaping (CGPoint) -> Bool, open: @escaping () -> Void) {
        if let hold = surface.gestureRecognizers?.first(where: { $0 is DeckMenuHold }) as? DeckMenuHold {
            hold.eligible = eligible
            hold.open = open
            hold.delaysTouchesBegan = delay
            return
        }
        let hold = DeckMenuHold(target: nil, action: nil)
        hold.numberOfTouchesRequired = 2
        hold.minimumPressDuration = 0.5
        hold.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        hold.eligible = eligible
        hold.open = open
        hold.delaysTouchesBegan = delay
        hold.delaysTouchesEnded = false
        hold.delegate = hold
        hold.addTarget(hold, action: #selector(showMenu))
        surface.addGestureRecognizer(hold)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view else { return false }
        let point = touch.location(in: view)
        return DeckPlayVisibility.acceptsTouch(y: point.y, safeTop: view.safeAreaInsets.top) && eligible?(point) == true
    }

    @objc private func showMenu() {
        guard state == .began, numberOfTouches == 2,
              (0..<2).allSatisfy({ eligible?(location(ofTouch: $0, in: view)) == true }) else { return }
        BCDTouchHaptic.tap()
        open?()
    }
}
#endif
