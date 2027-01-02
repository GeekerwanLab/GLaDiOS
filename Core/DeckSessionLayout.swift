// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Positions are saved as fractions of the window, compatible with the previous
/// floating menu button. UIKit and SwiftUI use the very same resulting rectangle.
struct DeckPlayLayout {
    enum Tool: String { case fold, keyboard, pad, layouts, edit, help, escape, menu }
    let tools: [Tool]
    let frame: CGRect
    static let button: CGFloat = 44

    init(viewport: CGSize, safe: CGRect, anchor: CGPoint, shift: CGSize = .zero,
         collapsed: Bool, layouts: Bool, help: Bool = false,
         highlightHelp: Bool = false, quickSwitch: Bool = false, escape: Bool = false,
         noticeOnly: Bool = false, avoiding: [CGRect] = [], turnOrder: CGRect? = nil) {
        var keys: [Tool] = [.fold]
        if collapsed && quickSwitch { keys.append(.pad) }
        if !collapsed {
            keys += [.keyboard, .pad]
            if layouts { keys.append(.layouts) }
            keys.append(.edit)
        }
        if help && (!collapsed || highlightHelp) { keys.append(.help) }
        // On narrow screens Esc remains available in the menu. Always
        // keep an actual menu button, including when a service needs help.
        let slots = Int(min(8, max(0, safe.width - 4) / Self.button))
        if escape && !collapsed && keys.count + 2 <= slots { keys.append(.escape) }
        keys.append(.menu)
        if escape && keys.count > slots {
            for extra in [Tool.edit, .layouts, .keyboard, .pad, .help] where keys.count > slots {
                if extra == .help && highlightHelp { continue }
                keys.removeAll { $0 == extra }
            }
        }
        if noticeOnly { keys = [.help] }
        tools = keys
        // Only the glyphs draw pixels. Do not expand invisible hit areas on iPad.
        let width = CGFloat(keys.count) * Self.button
        let height = Self.button
        func start(_ n: CGFloat, _ span: CGFloat, _ delta: CGFloat,
                   _ size: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
            let middle = (n.isFinite ? min(1, max(0, n)) : 0.5) * span
            let gap = min(2, max(0, (upper - lower - size) / 2))
            return min(max(lower + gap, middle + delta - size / 2), max(lower + gap, upper - gap - size))
        }
        var requested = CGRect(x: start(anchor.x, viewport.width, shift.width, width, safe.minX, safe.maxX),
                               y: start(anchor.y, viewport.height, shift.height, height, safe.minY, safe.maxY),
                               width: width, height: height)
        guard shift == .zero else { frame = requested; return }
        var blocks = avoiding
        if let turnOrder {
            // Reserve the initiative portraits even when the bar is dim.
            // Prefer the left corner, away from the minimap. A wide bar
            // on a phone can park just below the portraits instead.
            blocks.append(turnOrder)
            if requested.intersects(turnOrder) { requested.origin.x = safe.minX + 2 }
        }
        frame = Self.park(requested, in: safe, avoiding: blocks)
    }

    /// All six automatic HUD slots can be occupied, even on a large tablet.
    /// Only move a colliding automatic placement. Try the unused bands around
    /// the picture before using space inside the game.
    static func freeHUDOrigin(_ frame: CGRect, in safe: CGRect, bars: [CGRect], avoiding controls: [CGRect]) -> CGPoint {
        guard frame.width > 0, frame.height > 0, safe.contains(frame),
              controls.contains(where: { $0.intersects(frame) }) else { return frame.origin }
        for area in bars.map({ $0.insetBy(dx: 6, dy: 6).intersection(safe) }) + [safe] {
            guard !area.isNull, area.width >= frame.width, area.height >= frame.height else { continue }
            var candidate = frame
            candidate.origin.x = min(max(frame.minX, area.minX), area.maxX - frame.width)
            candidate.origin.y = min(max(frame.minY, area.minY), area.maxY - frame.height)
            let found = park(candidate, in: area, avoiding: controls, margin: 0)
            guard !controls.contains(where: { $0.intersects(found) }) else { continue }
            // With a portrait pad below and the toolbar above, the nearest
            // free row to a blocked bottom slot can bisect the picture.
            // After exhausting letterboxes, try the opposite edge as well.
            if area == safe, safe.height > safe.width {
                var opposite = candidate
                opposite.origin.y = safe.minY + (safe.maxY - candidate.maxY)
                let other = park(opposite, in: safe, avoiding: controls, margin: 0)
                if abs(other.midY - safe.midY) > abs(found.midY - safe.midY),
                   !controls.contains(where: { $0.intersects(other) }) { return other.origin }
            }
            return found.origin
        }
        return frame.origin
    }

    /// Check the nearest free interval on each row where an obstacle starts
    /// or ends. Only invoked when the layout changes. The saved anchor is
    /// independent of the adjustment, and a drag always tracks the finger.
    private static func park(_ preferred: CGRect, in safe: CGRect, avoiding controls: [CGRect], margin: CGFloat = 2) -> CGRect {
        let limits = safe.insetBy(dx: margin, dy: margin)
        guard limits.contains(preferred), controls.contains(where: {
            $0.insetBy(dx: -4, dy: -4).intersects(preferred)
        }) else { return preferred }
        let blocks = controls.filter { !$0.isEmpty && !$0.isInfinite }
            .map { $0.insetBy(dx: -4, dy: -4).integral }.sorted { $0.minX < $1.minX }
        var best = preferred
        var score = CGFloat.infinity
        func check(_ y: CGFloat) {
            guard y >= limits.minY, y + preferred.height <= limits.maxY else { return }
            var cursor = limits.minX
            func gap(to right: CGFloat) {
                guard right - cursor >= preferred.width else { return }
                let x = max(cursor, min(preferred.minX, right - preferred.width))
                let dx = x - preferred.minX, dy = y - preferred.minY
                let cost = dx * dx + 2 * dy * dy  // prefer staying along the top edge
                if cost < score {
                    score = cost
                    best.origin = CGPoint(x: x, y: y)
                }
            }
            for block in blocks where block.maxY > y && block.minY < y + preferred.height {
                gap(to: min(block.minX, limits.maxX))
                cursor = max(cursor, block.maxX)
                if cursor > limits.maxX - preferred.width { return }
            }
            gap(to: limits.maxX)
        }
        check(preferred.minY)
        for block in blocks {
            check(block.maxY)
            check(block.minY - preferred.height)
        }
        return best
    }

    /// Drag from the visible center, even if a stored anchor was clamped to an edge.
    func moved(by delta: CGSize, in viewport: CGSize) -> CGPoint {
        CGPoint(x: (frame.midX + delta.width) / max(1, viewport.width),
                y: (frame.midY + delta.height) / max(1, viewport.height))
    }
}

enum DeckMenuNavigation {
    enum Direction { case up, down, left, right }

    /// Work with *content* frames. The header stays fixed while the list scrolls.
    /// On wrapped rows vertical moves prefer the closest column in the next line.
    static func next(_ id: String, _ direction: Direction, frames: [String: CGRect]) -> String? {
        guard let here = frames[id], !here.isEmpty else { return nil }
        let horizontal = direction == .left || direction == .right
        let sign: CGFloat = direction == .up || direction == .left ? -1 : 1
        typealias Candidate = (key: String, advance: CGFloat, cross: CGFloat)
        let candidates = frames.lazy.compactMap { key, rect -> Candidate? in
            guard key != id, !rect.isEmpty, !rect.isInfinite else { return nil }
            let dx = (rect.midX - here.midX) * sign
            let dy = (rect.midY - here.midY) * sign
            let sameLine = min(here.maxY, rect.maxY) - max(here.minY, rect.minY) > min(here.height, rect.height) / 2
            let advance = horizontal ? dx : dy
            guard advance > 1, sameLine == horizontal else { return nil }
            return (key, advance, horizontal ? abs(dy) : abs(dx))
        }

        // Anchor the tolerance to the nearest advance so successive ties cannot move it.
        guard let nearest = candidates.min(by: { $0.advance < $1.advance }) else { return nil }
        return candidates.filter { $0.advance <= nearest.advance + 1 }.min {
            ($0.cross, $0.key) < ($1.cross, $1.key)
        }?.key
    }
}

/// An absent override follows Settings. Capture that default once per session,
/// never look up preferences while routing a touch to the game.
struct DeckPlayVisibility: Equatable {
    static let key = "iDeck.playBar.visible"
    static var hint: String { deckText("隐藏后，在画面顶部双指按住半秒，或按手柄 Back + Start 打开游戏菜单。",
            "If hidden, hold two fingers at the top of the screen for half a second or press Back + Start on your controller to open the game menu.") }
    static var global: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    let fallback: Bool
    var override: Bool?
    var visible: Bool { override ?? fallback }

    init(fallback: Bool = Self.global, override: Bool? = nil) {
        self.fallback = fallback
        self.override = override
    }

    mutating func setVisible(_ on: Bool) {
        override = on == fallback ? nil : on
    }

    static func acceptsTouch(y: CGFloat, safeTop: CGFloat) -> Bool {
        y >= 0 && y <= safeTop + 72
    }
}
