// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

/// Compact gauge shared with the response preview. The highlighted segment
/// tracks the actual stick demand, including the game's dead-zone compensation.
struct DeckSteeringGauge: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width / 2, center = geo.size.height / 2
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.24)).frame(height: 4)
                Capsule().fill(DeckInk.active)
                    .frame(width: abs(value) * half, height: 4)
                    .offset(x: half + min(0, value) * half)
                Capsule().fill(.white).frame(width: 2, height: 10).offset(x: half - 1)
                Circle().fill(DeckInk.active).frame(width: 8, height: 8)
                    .position(x: half + value * half, y: center)
            }
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}

/// This replaces only the presented controls. The original layout and its
/// identifiers stay intact for editing, switching back and saving on exit.
struct DeckRaceOverlay: View {
    let sink: DeckPadSink
    let preferences: DeckRacePreferences
    let layout: DeckRaceLayout
    let tuning: DeckRaceTuning
    @State private var frame = DeckRaceFrame()
    @State private var motion = false

    var body: some View {
        ZStack {
            DeckRacePanel(layout: layout, tuning: tuning, frame: frame, motion: motion)
            DeckRaceInput(sink: sink, control: preferences.control, layout: layout, tuning: tuning) { next, available in
                frame = next
                motion = available
            }
            .accessibilityHidden(true)
        }
        .transaction { $0.animation = nil }
    }
}

/// Display the same normalized values that reach the virtual controller.
struct DeckRacePanel: View {
    let layout: DeckRaceLayout
    let tuning: DeckRaceTuning
    let frame: DeckRaceFrame
    let motion: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(DeckRaceKey.allCases, id: \.self) { key in
                if let rect = layout.frames[key] {
                    control(key, size: rect.size)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label(key))
                        .accessibilityIdentifier("race." + key.rawValue)
                        .accessibilityAddTraits(.isButton)
                }
            }
        }
    }

    private var wheelHint: String {
        if tuning.mode == .easy && frame.throttle > 0 {
            return motion ? deckText("自动油门", "Auto Gas")
                : deckText("自动油门 · 滑动转向", "Auto Gas · Drag to steer")
        }
        return motion ? deckText("轻点回正", "Tap to center") : deckText("滑动转向", "Drag to steer")
    }

    private func label(_ key: DeckRaceKey) -> String {
        switch key {
        case .gas: deckText("油门", "Gas")
        case .brake, .secondBrake: deckText("刹车", "Brake")
        case .menu: deckText("游戏菜单", "Game Menu")
        case .wheel: deckText("方向盘，轻点回正，左右拖动转向", "Steering wheel. Tap to center or drag to steer.")
        default: key.rawValue
        }
    }

    @ViewBuilder private func control(_ key: DeckRaceKey, size: CGSize) -> some View {
        let down = frame.pressed.contains(key)
        switch key {
        case .gas, .brake, .secondBrake:
            let amount = down ? (key == .gas ? frame.throttle : frame.brake) : 0
            let trigger = tuning.stickPedals ? (key == .gas ? "RS ↑" : "RS ↓") : (key == .gas ? "RT" : "LT")
            let tint = key == .gas ? DeckInk.success : DeckInk.danger
            let plate = RoundedRectangle(cornerRadius: min(22, size.width * 0.24), style: .continuous)
            ZStack {
                plate.fill(DeckInk.base.opacity(0.76))
                Rectangle().fill(tint.opacity(0.70))
                    .frame(height: size.height * amount)
                    .frame(height: size.height, alignment: .bottom)
                    .clipShape(plate)
                plate.fill(LinearGradient(colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .bottom))
                plate.strokeBorder(down ? .white : tint.opacity(0.85), lineWidth: down ? 2.5 : 1.5)
                VStack(spacing: 5) {
                    if size.height >= 92 {
                        HStack(spacing: 5) {
                            ForEach(0..<5, id: \.self) { _ in
                                Capsule().fill(.white.opacity(0.38)).frame(width: 4, height: min(34, size.height * 0.25))
                            }
                        }
                    }
                    Text(verbatim: label(key)).font(.system(size: min(21, size.width * 0.235), weight: .bold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Text(verbatim: down ? "\(Int((amount * 100).rounded()))%" : trigger)
                        .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(down ? .white : tint)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
            }
        case .wheel:
            let automatic = tuning.mode == .easy
            VStack(spacing: 2) {
                Image(systemName: "steeringwheel")
                    .font(.system(size: min(35, size.height * 0.42), weight: .medium))
                    .rotationEffect(.degrees(frame.steering * 90))
                    .foregroundStyle(down ? DeckInk.active : .white)
                DeckSteeringGauge(value: frame.steering)
                Text(verbatim: wheelHint)
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(automatic && frame.throttle > 0 ? DeckInk.success : .white)
            }
            .padding(.horizontal, min(16, size.width / 8))
            .frame(width: size.width, height: size.height)
            .background(DeckInk.base.opacity(0.74), in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.28)))
        default:
            ZStack {
                Circle().fill(down ? DeckInk.active : DeckInk.base.opacity(0.7))
                Circle().strokeBorder(.white.opacity(0.55), lineWidth: 1.5)
                if key == .menu { Image(systemName: "line.3.horizontal") }
                else { Text(verbatim: key.rawValue) }
            }
            .font(.system(size: 19, weight: .bold, design: .rounded))
            .foregroundStyle(down ? DeckInk.onAccent : .white)
        }
    }
}
