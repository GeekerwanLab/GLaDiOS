// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/// UIKit can round the reading before the app receives it. Keep the precision
/// it supplies and use the power state, never the percentage, to signal charge.
struct DeckBattery: Equatable, Sendable {
    enum State: Sendable { case unknown, unplugged, charging, full }

    let percent: Int
    let state: State

    init?(level: Float, state: State) {
        guard level.isFinite, (0...1).contains(level) else { return nil }
        percent = Int((level * 100).rounded())
        self.state = state
    }

    private var fullyCharged: Bool { state == .full && percent == 100 }
    var caption: String { fullyCharged ? "100%" : "≈\(percent)%" }

    func accessibilityLabel(in language: DeckLanguage = .current) -> String {
        if fullyCharged {
            return deckText("电量 100%，已充满", "Battery 100%, fully charged", in: language)
        }
        switch state {
        case .charging:
            return deckText("电量约 \(percent)%，正在充电", "Battery about \(percent)%, charging", in: language)
        case .full:
            return deckText("电量约 \(percent)%，已接通电源", "Battery about \(percent)%, plugged in", in: language)
        case .unplugged, .unknown:
            return deckText("电量约 \(percent)%", "Battery about \(percent)%", in: language)
        }
    }
}
