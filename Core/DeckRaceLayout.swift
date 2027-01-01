// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// One layout for drawing, hit testing, and avoidance by the floating bar.
/// Positions are local to the controls surface (including below a fold).
struct DeckRaceLayout: Equatable {
    var frames = [DeckRaceKey: CGRect]()
    var travel = 80.0

    init(_ pad: DeckPadLayout, tuning: DeckRaceTuning) {
        guard tuning.mode != .off else { return }
        let left = max(12, pad.left), right = max(12, pad.right)
        let top = max(8, pad.top) + 54, bottom = max(12, pad.bottom)
        let w = pad.width - left - right, h = pad.height - top - bottom
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return }
        let unit = min(1.25, w / 318, h / 202, 1 + max(0, h - 360) / 1200)
        let size = Double(tuning.size) / 100
        let button = min(54, max(44, 46 * unit), w / 6.3, h / 4)
        let gap = min(10 * unit, button / 5)
        let pedalWidth = min(max(76 * unit, 98 * unit * size), (w - 114 * unit) / 2)
        let pedalHeight = min(138 * unit * size, h - button - gap)
        let spread = max(button + gap, pedalWidth * 0.52)
        let offset = max((button + spread) / 2, pedalWidth / 2) + min(32 * unit, max(0, (w - 400) * 0.045))
        let low = pad.height - bottom - min(120, max(0, (h - 300) * 0.22))
        let mid = left + w / 2, row = low - pedalHeight - gap - button / 2
        let wing = min(offset, (w - 106 * unit) / 2)
        let l = left + wing, r = pad.width - right - wing
        func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect {
            CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
        }
        let easy = tuning.mode == .easy
        let swap = tuning.swapped && !easy
        frames[swap ? .gas : .brake] = box(l, low - pedalHeight / 2, pedalWidth, pedalHeight)
        frames[easy ? .secondBrake : swap ? .brake : .gas] = box(r, low - pedalHeight / 2, pedalWidth, pedalHeight)
        frames[.x] = box(l - spread / 2, row, button, button)
        frames[.y] = box(l + spread / 2, row, button, button)
        frames[.b] = box(r - spread / 2, row, button, button)
        frames[.a] = box(r + spread / 2, row, button, button)

        let available = r - l - max(pedalWidth, spread + button) - 2 * gap
        let width = min(180 * unit, available)
        let height = min(82 * unit, pedalHeight)
        frames[.wheel] = box(mid, low - height / 2, width, height)
        let menuX = available >= width + 2 * (gap + button) ? l + (spread + button) / 2 + gap + button / 2 : mid
        frames[.menu] = box(menuX, row, button, button)
        travel = max(48, min(110, pedalHeight * 0.72))
    }

    func hit(_ point: CGPoint) -> DeckRaceKey? {
        frames.first { $0.value.contains(point) }?.key
    }

    func obstacles(in area: CGRect) -> [CGRect] {
        // The HUD compares consecutive lists to invalidate its placement.
        // Recomputing the geometry must not change the order of those boxes.
        DeckRaceKey.allCases.compactMap { frames[$0]?.offsetBy(dx: area.minX, dy: area.minY) }
    }
}
