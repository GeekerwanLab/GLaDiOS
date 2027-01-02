// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// A tap confirms the current aim. Dragging the same key leaves the pointer
/// under visual control, away from the thumb, without committing a click.
struct DeckCRPGAim {
    let origin: CGPoint
    private var offset: CGPoint?
    private var delivered = CGPoint.zero
    var adjusting: Bool { offset != nil }

    init(at point: CGPoint) { origin = point }

    mutating func move(to point: CGPoint) -> CGPoint? {
        let dx = point.x - origin.x, dy = point.y - origin.y
        guard dx.isFinite, dy.isFinite else { return nil }
        if offset == nil {
            let distance = hypot(dx, dy)
            guard distance >= 8 else { return nil }
            offset = CGPoint(x: dx * 8 / distance, y: dy * 8 / distance)
        }
        guard let offset else { return nil }
        // Accumulate before rounding so even a slow drag works for a
        // guest that accepts only whole pixels of relative motion.
        let total = CGPoint(x: ((dx - offset.x) / 2).rounded(), y: ((dy - offset.y) / 2).rounded())
        guard total != delivered else { return nil }
        defer { delivered = total }
        return CGPoint(x: total.x - delivered.x, y: total.y - delivered.y)
    }
}

/// Keep the aim and cancel buttons stationary when opening the second page.
/// Everything is in screen points, including the hit region of a folded strip.
struct DeckCRPGLayout: Equatable {
    /// BG3 draws the initiative row and the target's health in the upper
    /// center. Size the exclusion with the picture, independent of language.
    static func turnOrder(in viewport: CGSize) -> CGRect {
        let width = viewport.width * 3 / 8
        return CGRect(x: (viewport.width - width) / 2, y: 0, width: width,
                      height: min(viewport.width, viewport.height) * 0.16)
    }

    enum Page { case folded, basic, expanded }
    enum Tool: String {
        case highlight, confirm, cancel, more, sight, center, jump, tactical, party, map, turn, fold, unfold
    }

    let frame: CGRect
    let columns: [[Tool]]
    let key: CGSize
    let gap: CGFloat
    let dock: DeckPointerMap.Sidebar
    let position: Int?

    /// Only the buttons and the gaps between them own touches. In the wider
    /// layout the area above the extra keys belongs to the game.
    var hitRegions: [CGRect] {
        guard let first = columns.first, let last = columns.last,
              first.count != last.count else { return [frame] }
        let rows = CGFloat(min(first.count, last.count))
        let (lower, upper) = frame.divided(atDistance: rows * (key.height + gap) - gap, from: .maxYEdge)
        let x = first.count > last.count ? frame.minX : frame.maxX - key.width
        return [CGRect(x: x, y: upper.minY, width: key.width, height: upper.height), lower]
    }

    init?(in safe: CGRect, side: DeckPointerMap.Sidebar, page: Page, position: Int? = nil, drag: CGSize = .zero) {
        guard safe.width.isFinite, safe.height.isFinite, safe.width >= 168, safe.height >= 200 else { return nil }
        let wide = min(safe.width, safe.height) >= 600
        gap = wide ? 4 : 2
        let width = min(wide ? 62.0 : 54.0, floor((safe.width - 16 - 2 * gap) / 3))
        let height = min(wide ? 56.0 : 46.0, floor((safe.height - 16 - 3 * gap) / 4))
        key = CGSize(width: width, height: height)
        let main: [Tool] = [.highlight, .confirm, .cancel, .more]
        switch page {
        case .basic: columns = [main]
        case .folded: columns = [[.unfold]]
        case .expanded:
            // In the nautiloid helm a turn timer appears below the minimap
            // and combat messages appear below the keys. Fit two short rows
            // in between when they take at most a third of a landscape tablet.
            let extra: [[Tool]]
            if wide, safe.width > safe.height, 5 * width + 4 * gap <= safe.width / 3 {
                extra = [[.party, .map], [.turn, .fold], [.center, .jump], [.tactical, .sight]]
            } else {
                extra = [[.sight, .center, .party, .map], [.tactical, .jump, .turn, .fold]]
            }
            columns = side == .right ? Array(extra.reversed()) + [main] : [main] + extra
        }
        let w = CGFloat(columns.count) * (width + gap) - gap
        let full = 4 * height + 3 * gap
        let h = page == .folded ? height : full
        let inset = wide ? 12.0 : 6.0
        let left = safe.minX + inset, right = safe.maxX - inset - w
        let x = min(right, max(left, (side == .right ? right : left) + drag.width))
        dock = x + w / 2 < safe.midX ? .left : .right
        // Keep More and the folded + under the same thumb. Save a fraction
        // of the available travel so a rotation never strands a button.
        let top = safe.minY + inset
        let travel = max(0, safe.height - 2 * inset - full)
        let initial = position.map { CGFloat($0) / 1000 * travel } ?? (travel / 2 + safe.height * 0.045)
        let offset = min(travel, max(0, min(travel, initial) + drag.height))
        self.position = drag.height == 0 || travel == 0 ? position : Int((offset / travel * 1000).rounded())
        let y = top + offset + full - h
        frame = CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
    }
}
