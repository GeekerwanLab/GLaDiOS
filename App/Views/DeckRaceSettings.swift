// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

struct DeckRaceExpanded: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension DeckRaceTuning.Mode {
    var title: String {
        switch self {
        case .off: deckText("关闭", "Off")
        case .standard: deckText("标准", "Standard")
        case .easy: deckText("轻松", "Easy")
        }
    }
}

private extension DeckRaceTuning.Response {
    var title: String {
        switch self {
        case .steady: deckText("稳健", "Steady")
        case .balanced: deckText("均衡", "Balanced")
        case .quick: deckText("灵敏", "Quick")
        }
    }
}

struct DeckRaceDisclosure: View {
    let prefix: String?
    @ObservedObject var preferences: DeckRacePreferences
    let showControls: () -> Void
    @State private var expanded = false
    @Environment(\.deckPointerScroll) private var scroller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 8) {
                    Label(deckText("赛车方向盘", "Racing Wheel"), systemImage: "steeringwheel")
                        .font(.headline)
                    Spacer(minLength: 2)
                    Text(verbatim: preferences.enabled ? preferences.tuning.mode.title : DeckRaceTuning.Mode.off.title)
                        .font(.subheadline).foregroundStyle(DeckInk.active)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.bold())
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(DeckPress())
            .accessibilityIdentifier("session.race.settings")
            .raceFocus(prefix, "race") { expanded.toggle() }
            .preference(key: DeckRaceExpanded.self, value: expanded)
            if expanded {
                if preferences.available {
                    DeckRaceSettings(prefix: prefix, preferences: preferences, showControls: showControls)
                } else {
                    Text(verbatim: preferences === DeckRacePreferences.windows
                         ? deckText("请先启用虚拟手柄输入，再启动游戏。", "Enable virtual gamepad input and restart the game.")
                         : deckText("请在游戏选项的「操控」中选择 Xbox 手柄输入，再启动游戏。",
                                    "Select Xbox Controller Input in Game Options under Controls, then restart the game."))
                        .font(.subheadline).foregroundStyle(DeckInk.muted)
                }
            }
        }
        .onChange(of: expanded) { _, open in
            guard open, let prefix else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                scroller?.scrollTo(prefix + ".race", anchor: .top)
            }
        }
    }
}

struct DeckRaceSettings: View {
    let prefix: String?
    @ObservedObject var preferences: DeckRacePreferences
    let showControls: () -> Void
    @State private var angle = 0.0
    @State private var testing = false
    @State private var unavailable = false
    private var tuning: DeckRaceTuning { preferences.tuning }

    private func change<T>(_ key: WritableKeyPath<DeckRaceTuning, T>, _ value: T) {
        var next = tuning
        next[keyPath: key] = value
        preferences.update(next)
    }

    private func choose(_ mode: DeckRaceTuning.Mode) {
        change(\.mode, mode)
        if mode != .off { showControls() }
        else { testing = false }
    }

    private var hint: String {
        switch tuning.mode {
        case .off:
            deckText("用陀螺仪控制左摇杆，像转方向盘一样转动设备。开启后临时替换屏幕布局，关闭后恢复。每款游戏单独保存。",
                     "Turn the device like a wheel to steer with the gyro on the left stick. This replaces the on-screen layout until switched off. Saved per game.")
        case .standard:
            deckText("按住踏板加速或刹车，向上滑可减轻力度。同时按住时刹车优先。",
                     "Hold a pedal to accelerate or brake. Slide up for lighter pressure. Braking takes priority.")
        case .easy:
            deckText("全程自动加速。按住任一刹车踏板会松油门并制动，松开后自动加速。",
                     "Full automatic throttle. Hold either brake pedal to cut the gas and slow down. Release to accelerate again.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 3) {
                ForEach(DeckRaceTuning.Mode.allCases, id: \.self) { mode in
                    let on = tuning.mode == mode
                    Button { choose(mode) } label: {
                        Text(verbatim: mode.title).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(on ? DeckInk.onAccent : DeckInk.shell)
                            .background(on ? DeckInk.active : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("session.race." + mode.rawValue)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .raceFocus(prefix, "race." + mode.rawValue) { choose(mode) }
                }
            }
            .padding(4)
            .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 13))
            Text(verbatim: hint).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            if tuning.mode != .off {
                Text(verbatim: deckText("握正设备再返回游戏。轻点方向盘重新校准，左右拖动也能转向。使用方向盘时暂停陀螺仪瞄准。",
                                        "Hold the device straight as you return to play. Tap the wheel to recenter or drag it to steer. Gyro aiming pauses while the wheel is on."))
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal: false, vertical: true)
                presets
                preview
                slider(deckText("单侧打满角度", "Full Lock per Side"), "lock", \.lock, 15...90, step: 5, unit: "°")
                slider(deckText("中心死区", "Center Dead Zone"), "dead", \.deadZone, 0...8, step: 1, unit: "°")
                slider(deckText("微调精度", "Fine Control"), "precision", \.precision, 0...100)
                slider(deckText("转向平滑", "Smoothing"), "smoothing", \.smoothing, 0...120, unit: " ms")
                slider(deckText("游戏死区补偿", "Game Dead Zone Boost"), "boost", \.compensation, 0...30, step: 1)
                Text(verbatim: deckText("小弯太灵敏时，调大打满角度或微调精度。转向偏慢时，降低平滑。轻转没反应时，提高补偿。",
                                        "Increase full lock or fine control for gentler turns. Lower smoothing for a faster response. Raise boost if small turns do nothing."))
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal: false, vertical: true)
                slider(deckText("踏板大小", "Pedal Size"), "size", \.size, 75...135)
                toggle(deckText("反转方向", "Invert Steering"), "invert", \.inverted)
                if tuning.mode == .standard {
                    toggle(deckText("左右互换踏板", "Swap Pedals"), "swap", \.swapped)
                }
                toggle(deckText("踏板映射到右摇杆", "Use Right Stick for Pedals"), "stick", \.stickPedals)
                Text(verbatim: tuning.stickPedals
                     ? deckText("右摇杆上推加速，下推刹车。", "Right stick up accelerates and down brakes.")
                     : deckText("RT 加速，LT 刹车。", "RT accelerates and LT brakes."))
                    .font(.footnote).foregroundStyle(DeckInk.muted)
                Divider().overlay(DeckInk.line)
                HStack {
                    Text(verbatim: deckText("按游戏自动保存", "Saved per game")).font(.footnote).foregroundStyle(DeckInk.muted)
                    Spacer()
                    Button(deckText("恢复默认", "Restore Defaults")) { reset() }
                        .font(.subheadline.bold()).foregroundStyle(DeckInk.active).frame(minHeight: 44)
                        .accessibilityIdentifier("session.race.reset")
                        .raceFocus(prefix, "race.reset", reset)
                }
            }
        }
        .foregroundStyle(DeckInk.shell)
        .padding(12)
        .background(DeckInk.inset.opacity(0.8), in: RoundedRectangle(cornerRadius: 16))
        .transaction { $0.animation = nil }
    }

    private func reset() {
        preferences.update(DeckRaceTuning(mode: tuning.mode))
        testing = false
        angle = 0
    }

    private var presets: some View {
        HStack(spacing: 6) {
            ForEach(DeckRaceTuning.Response.allCases, id: \.self) { choice in
                let on = tuning.applying(choice) == tuning
                Button { preferences.update(tuning.applying(choice)) } label: {
                    VStack(spacing: 2) {
                        Text(verbatim: choice.title).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.75)
                        Text("\(tuning.applying(choice).lock)°").font(.caption.monospacedDigit())
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(on ? DeckInk.active : DeckInk.shell)
                    .background(on ? DeckInk.active.opacity(0.14) : .black.opacity(0.22), in: RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(on ? DeckInk.active : DeckInk.line))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("session.race." + choice.rawValue)
                .accessibilityAddTraits(on ? .isSelected : [])
                .raceFocus(prefix, "race." + choice.rawValue) { preferences.update(tuning.applying(choice)) }
            }
        }
    }

    private var preview: some View {
        let value = tuning.response(degrees: angle)
        return VStack(spacing: 4) {
            HStack {
                Button { testing.toggle() } label: {
                    Label(testing ? deckText("结束试转", "End Test") : deckText("体感试转", "Test Tilt"),
                          systemImage: testing ? "stop.circle" : "steeringwheel")
                        .foregroundStyle(DeckInk.active).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("session.race.sensor")
                .raceFocus(prefix, "race.sensor") { testing.toggle() }
                Spacer()
                Text(verbatim: "\(Int(angle.rounded()))°  →  \(Int((100 * value).rounded()))%").monospacedDigit()
            }
            .font(.subheadline.bold())
            DeckSteeringGauge(value: value).padding(.horizontal, 14)
            if testing {
                Text(verbatim: deckText("转动设备查看左摇杆读数。试转不会操作游戏。",
                                        "Turn the device to check left stick output. This test sends no game input."))
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Slider(value: $angle, in: -90...90, step: 1, onEditingChanged: { if !$0 { angle = 0 } })
                    .tint(DeckInk.active).accessibilityLabel(deckText("模拟转动角度", "Test Steering Angle"))
                    .accessibilityIdentifier("session.race.trial")
                if unavailable {
                    Text(verbatim: deckText("体感不可用。拖动滑块试转，游戏中可左右拖动方向盘。",
                                            "Motion unavailable. Try the slider here or drag the wheel in the game."))
                        .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 12))
        .task(id: testing) {
            guard testing else { return }
            unavailable = false
            defer { angle = 0; testing = false }
            guard let sensor = DeckRaceSensor() else { unavailable = true; return }
            defer { sensor.stop() }
            var wheel = DeckRaceWheel()
            while !Task.isCancelled {
                if let sample = sensor.read() {
                    _ = wheel.update(sample, tuning: preferences.tuning)
                    angle = (wheel.filtered * 10).rounded() / 10
                } else if sensor.stalled { unavailable = true; return }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            testing = false
        }
    }

    private func slider(_ label: String, _ id: String, _ key: WritableKeyPath<DeckRaceTuning, Int>,
                        _ range: ClosedRange<Int>, step: Int = 5, unit: String = "%") -> some View {
        let value = tuning[keyPath: key]
        let content = VStack(spacing: 0) {
            HStack {
                Text(verbatim: label)
                Spacer()
                Text(verbatim: String(value) + unit).monospacedDigit().foregroundStyle(DeckInk.active)
            }
            .font(.subheadline.weight(.medium))
            Slider(value: Binding(get: { Double(tuning[keyPath: key]) }, set: { change(key, Int($0.rounded())) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step))
                .tint(DeckInk.active).frame(minHeight: 40)
                .accessibilityLabel(label).accessibilityValue(String(value) + unit)
                .accessibilityIdentifier("session.race." + id)
        }
        #if IDECK_MAC_LAB
        return content
        #else
        return content.bcdTouchStepper(prefix, "race." + id, value: Double(value)) { direction in
            change(key, value + direction * step)
        }
        #endif
    }

    private func toggle(_ label: String, _ id: String, _ key: WritableKeyPath<DeckRaceTuning, Bool>) -> some View {
        Toggle(label, isOn: Binding(get: { tuning[keyPath: key] }, set: { change(key, $0) }))
            .tint(DeckInk.active).frame(minHeight: 44)
            .accessibilityIdentifier("session.race." + id)
            .raceFocus(prefix, "race." + id) { change(key, !tuning[keyPath: key]) }
    }
}

private extension View {
    @ViewBuilder func raceFocus(_ prefix: String?, _ item: String, _ action: @escaping () -> Void) -> some View {
        #if IDECK_MAC_LAB
        self
        #else
        self.bcdTouchFocus(prefix, item, radius: 10, action: action)
        #endif
    }
}
