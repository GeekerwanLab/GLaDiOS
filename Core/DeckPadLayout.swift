// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Geometry for the full controller, in points in the actual controls window.
/// The same calculation drives the two game hosts, the editor and the preview.
struct DeckPadLayout: Equatable {
    var width, height: Double
    var left = 0.0, right = 0.0, top = 0.0, bottom = 0.0

    struct Button: Equatable {
        let name: String
        let x, y: Double       // normalized centre, as saved by the editor
        let diameter: Double   // before applying the action's shape
    }

    func buttons(mirrored: Bool = false) -> [Button] {
        let l = max(16, left), r = max(16, right)
        let t = max(8, top), b = max(8, bottom)
        let w = width - l - r, h = height - t - b
        guard w > 0, h > 0, w.isFinite, h.isFinite else { return [] }

        // Work in points at phone scale. Keep the whole group within reach
        // of one hand on a tablet instead of stretching it with the display.
        let key = 44.0, face = 46.0, stickRadius = 44.0, systemHeight = 32.0
        let step = 41.0, diamondRadius = step + face / 2
        let minGap = 8.0, shoulderX = 60.0
        let shoulderDiameter = key / 0.74
        // Stack to the stick centre: top margin, two shoulders, diamond,
        // upper half of the stick and the three gaps between them.
        let aboveStick = 6 + 2 * key + 2 * diamondRadius + stickRadius + 3 * minGap
        let systemBase = 30.0, bottomPadding = systemHeight / 2 + 10
        let baseHeight = aboveStick + systemBase + bottomPadding
        let nominal = min(1.18, 1 + max(0, min(w, h) - baseHeight) / 1050, w / 288)

        // The Mac game bar can expand to eight buttons. Reserve a row if
        // it cannot fit between the shoulders, easing it in as width shrinks.
        let shoulderEdge = (shoulderX + shoulderDiameter * 0.8) * min(nominal, h / baseHeight)
        let room = width - 2 * (max(l, r) + shoulderEdge)
        let header = min(54, max(0, 8 * key + 8 + 54 - room), h * 0.2)
        let available = h - header

        // Slide View/Menu below the sticks as their inboard space disappears.
        let narrow = min(1, max(0, (456 - w / min(nominal, available / baseHeight)) / 60))
        let systemDrop = systemBase + 42 * narrow
        let belowStick = systemDrop + bottomPadding
        let stack = aboveStick + belowStick
        let unit = min(nominal, available / stack)

        // The editor's smallest saved diameter is 32 points. In short
        // windows reclaim outer padding for the larger diamond and separate
        // its left and right buttons. Keep scaling during transient resizes.
        let minimum = min(55, 32 / unit)
        let extra = max(0, (minimum - face) / 2)
        let stepX = step + extra
        let half = w / (2 * unit)
        let spare = max(0, available / unit - stack)
        let gap = minGap + min(6, spare / 6)
        // Phone portrait leaves most spare height above the hands. Wide
        // tablets put a little more below, closer to a mid-edge grip.
        let grip = 0.08 + 0.20 * min(1, max(0, (w - 360) / 360))
        let stickY = height - b - unit * (belowStick - extra + grip * (spare - 3 * (gap - minGap)))

        // Follow the available width on phones, cap the reach on tablets.
        // In portrait leave room for a pair of stick clicks in the middle.
        let restingX = min(96, max(68, w / 10))
        let stickX = min(restingX, max(50, half - 104))
        let clickX = min(half - 26, stickX + 78)
        let clickRise = 24 + max(0, 78 - (clickX - stickX))
        let systemX = min(half - 45, stickX + 94)
        let clusterX = min(76, half - 70)
        let cluster = stickRadius + gap + diamondRadius + extra
        let bumper = cluster + diamondRadius + extra + gap + key / 2
        let trigger = bumper + key + gap

        var result = [Button]()
        result.reserveCapacity(18)
        func add(_ name: String, _ rightHand: Bool, _ x: Double, _ rise: Double, _ diameter: Double) {
            // Respect the editor's 3% clamp on very wide, shallow windows.
            let offset = max(x * unit, 0.03 * width - min(l, r))
            let center = rightHand != mirrored ? width - r - offset : l + offset
            result.append(Button(name: name, x: center / width, y: (stickY - rise * unit) / height,
                                 diameter: max(minimum, diameter) * unit))
        }
        // Preserve action order and the stored names used by both input paths.
        add("LS", false, stickX, 0, 2 * stickRadius)
        add("RS", true, stickX, 0, 2 * stickRadius)
        // BCDTouchGeometry uses height factors 0.74, 0.5 and 0.8 for the
        // wide shoulders, system pills and small stick-click buttons.
        add("LT", false, shoulderX, trigger, shoulderDiameter)
        add("LB", false, shoulderX, bumper, shoulderDiameter)
        add("RB", true, shoulderX, bumper, shoulderDiameter)
        add("RT", true, shoulderX, trigger, shoulderDiameter)
        // Move the D-pad to the other hand without reversing its directions.
        let dpadStep = mirrored ? -stepX : stepX
        add("D↑", false, clusterX, cluster + step, key)
        add("D←", false, clusterX - dpadStep, cluster, key)
        add("D→", false, clusterX + dpadStep, cluster, key)
        add("D↓", false, clusterX, cluster - step, key)
        add("Y", true, clusterX, cluster + step, face)
        add("X", true, clusterX + stepX, cluster, face)
        add("B", true, clusterX - stepX, cluster, face)
        add("A", true, clusterX, cluster - step, face)
        add("View", false, systemX, -systemDrop, systemHeight / 0.5)
        add("Menu", true, systemX, -systemDrop, systemHeight / 0.5)
        add("L3", false, clickX, clickRise, key / 0.8)
        add("R3", true, clickX, clickRise, key / 0.8)
        return result
    }
}
