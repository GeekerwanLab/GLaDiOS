// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI
import UIKit
import CoreMotion

/// A session selects the title once. No preferences or disk access on a
/// motion sample. Mac windows own separate sessions and touch owners.
@MainActor final class DeckRacePreferences: ObservableObject {
    static let windows = DeckRacePreferences()
    let control = UUID()
    var pad = DeckPadLayout(width: 0, height: 0)
    var layout: DeckRaceLayout { DeckRaceLayout(pad, tuning: tuning) }
    @Published private(set) var tuning = DeckRaceTuning()
    private let defaults: UserDefaults
    private var key: String?
    private(set) var available = true
    var enabled: Bool { available && tuning.mode != .off }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        #if IDECK_PREVIEW
        select("preview")
        #endif
    }

    func select(_ game: String?, available: Bool = true) {
        self.available = available
        key = game.map { "GLaDiOS.racing.v1." + $0 }
        tuning = key.flatMap { defaults.data(forKey: $0) }
            .flatMap { try? JSONDecoder().decode(DeckRaceTuning.self, from: $0) }?.sanitized ?? DeckRaceTuning()
    }

    func update(_ next: DeckRaceTuning) {
        let t = next.sanitized
        guard t != tuning else { return }
        tuning = t
        guard let key else { return }
        if t == DeckRaceTuning() { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(t) { defaults.set(data, forKey: key) }
    }

    func turnOff() {
        var next = tuning
        next.mode = .off
        update(next)
    }
}

extension DeckRaceLayout {
    init(area: CGRect, viewport: CGSize, insets: EdgeInsets, tuning: DeckRaceTuning) {
        self.init(DeckPadLayout(width: area.width, height: area.height,
                                left: max(0, insets.leading - area.minX),
                                right: max(0, insets.trailing + area.maxX - viewport.width),
                                top: max(0, insets.top - area.minY),
                                bottom: max(0, insets.bottom + area.maxY - viewport.height)), tuning: tuning)
    }
}

/// A short-lived reader shared by play and the isolated tuning preview.
/// Check for distinct samples against a local clock. A sensor timestamp
/// and the app's uptime can otherwise diverge across device sleep.
@MainActor final class DeckRaceSensor {
    private let manager = CMMotionManager()
    private var stamp: TimeInterval?
    private var received = ProcessInfo.processInfo.systemUptime

    init?() {
        guard manager.isDeviceMotionAvailable else { return nil }
        manager.deviceMotionUpdateInterval = 1.0 / 100
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
    }

    func stop() { manager.stopDeviceMotionUpdates() }

    var stalled: Bool {
        ProcessInfo.processInfo.systemUptime - received > (stamp == nil ? 0.75 : DeckRaceWheel.timeout)
    }

    func read() -> DeckRaceWheel.Sample? {
        guard let data = manager.deviceMotion, data.timestamp != stamp else { return nil }
        let sample = DeckRaceWheel.Sample(time: data.timestamp, gravityX: data.gravity.x, gravityY: data.gravity.y,
                                          rotationZ: data.rotationRate.z)
        guard sample.valid else { return nil }
        stamp = sample.time
        received = ProcessInfo.processInfo.systemUptime
        return sample
    }
}

extension DeckRaceFrame {
    /// One ownership update avoids a frame with both triggers held when
    /// braking at full throttle. Physical controllers still merge normally.
    func gamepad(stickPedals: Bool) -> GamepadSample {
        var sample = GamepadSample(lx: GamepadSample.axis(steering))
        if stickPedals {
            sample.ry = GamepadSample.axis(throttle - brake)
        } else {
            sample.lt = UInt8((brake * 255).rounded())
            sample.rt = UInt8((throttle * 255).rounded())
        }
        for key in pressed { sample.buttons |= TouchPadAction.buttons[key.rawValue] ?? 0 }
        return sample
    }
}

struct DeckRaceInput: UIViewRepresentable {
    let sink: DeckPadSink
    let control: UUID
    let layout: DeckRaceLayout
    let tuning: DeckRaceTuning
    let draw: (DeckRaceFrame, Bool) -> Void

    func makeUIView(context: Context) -> DeckRaceInputView { DeckRaceInputView() }
    func updateUIView(_ view: DeckRaceInputView, context: Context) { view.configure(self) }
    static func dismantleUIView(_ view: DeckRaceInputView, coordinator: ()) { view.detach() }
}

/// The motion service runs only while this layer owns gameplay. Poll the
/// newest sensor sample once per display tick, never queue stale samples
/// behind the render thread. Touch changes take effect immediately.
final class DeckRaceInputView: UIView {
    private var config: DeckRaceInput?
    private var owner = UUID()
    private var contacts = DeckRaceContacts<ObjectIdentifier>()
    private var wheel = DeckRaceWheel()
    private var steering = 0.0
    private var motion: DeckRaceSensor?
    private var link: CADisplayLink?
    private var lastPad: GamepadSample?
    private var lastFrame: DeckRaceFrame?
    private var generation = 0
    private var running = false
    private var suspended = false
    private var keyboard = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        let center = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification, UIApplication.didBecomeActiveNotification,
                     UIScene.willDeactivateNotification, UIScene.didActivateNotification,
                     UIWindow.didBecomeKeyNotification, UIWindow.didResignKeyNotification,
                     UIWindow.didBecomeVisibleNotification, UIWindow.didBecomeHiddenNotification,
                     UIResponder.keyboardWillShowNotification, UIResponder.keyboardDidHideNotification] {
            center.addObserver(self, selector: #selector(changed(_:)), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ next: DeckRaceInput) {
        if let old = config, old.control != next.control || old.sink !== next.sink ||
            old.layout != next.layout || old.tuning != next.tuning {
            stop()
        }
        config = next
        if !running { scheduleStart() }
    }

    func detach() {
        stop()
        config = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stop()
        if window != nil { scheduleStart() }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        config?.layout.hit(point) != nil
    }

    @objc private func changed(_ note: Notification) {
        if let scene = note.object as? UIScene, scene !== window?.windowScene { return }
        if let other = note.object as? UIWindow {
            guard let window, other.windowScene === window.windowScene else { return }
            if other !== window && (note.name == UIWindow.didBecomeHiddenNotification ||
                                    note.name == UIWindow.didBecomeVisibleNotification) { return }
        }
        switch note.name {
        case UIApplication.willResignActiveNotification: suspended = true
        case UIApplication.didBecomeActiveNotification: suspended = false
        case UIResponder.keyboardWillShowNotification: keyboard = true
        case UIResponder.keyboardDidHideNotification: keyboard = false
        case UIScene.willDeactivateNotification, UIWindow.didResignKeyNotification, UIWindow.didBecomeHiddenNotification:
            stop()
            return
        default: break
        }
        if keyboard || suspended { stop() } else { scheduleStart() }
    }

    private var canPlay: Bool {
        guard let window, !window.isHidden, !suspended, !keyboard,
              window.windowScene?.activationState == .foregroundActive,
              UIApplication.shared.applicationState == .active, let config,
              config.tuning.mode != .off, !config.layout.frames.isEmpty else { return false }
        #if !IDECK_PREVIEW || DECK_MAC_PREVIEW
        if let mac = config.sink as? DeckTouch {
            return window.isKeyWindow && !mac.mappingPaused && mac.gamepad != nil
        }
        #endif
        #if !IDECK_MAC_LAB && !IDECK_PREVIEW
        if config.sink is GamepadInput {
            let library = LibraryModel.shared, model = TouchControlsModel.shared
            return library.current != nil && !library.desktopHome && !library.blocksGameplayTouch &&
                model.visible && !model.editing && !model.sessionPanel && LibraryKeyboard.window == nil &&
                DeckRacePreferences.windows.enabled
        }
        #endif
        return true
    }

    private var inputGeneration: Int {
        #if !IDECK_PREVIEW || DECK_MAC_PREVIEW
        if let mac = config?.sink as? DeckTouch { return mac.resetGeneration }
        #endif
        #if !IDECK_MAC_LAB && !IDECK_PREVIEW
        return GamepadInput.shared.deckTouchGeneration
        #else
        return 0
        #endif
    }

    private func scheduleStart() {
        // The host publishes the set of accepted controls during this layout pass.
        DispatchQueue.main.async { [weak self] in self?.start() }
    }

    private func start() {
        guard canPlay, !running else { return }
        running = true
        generation = inputGeneration
        if let sensor = DeckRaceSensor() {
            motion = sensor
            let display = CADisplayLink(target: self, selector: #selector(tick))
            display.add(to: .main, forMode: .common)
            link = display
        }
        publish()
    }

    private func release() {
        contacts = .init()
        wheel.center()
        steering = 0
        if lastPad != nil, let config {
            config.sink.touch(owner: owner, control: config.control, value: nil)
        }
        lastPad = nil
        lastFrame = nil
        owner = UUID()
    }

    private func stop() {
        guard running else { return }
        running = false
        stopMotion()
        release()
    }

    private func stopMotion() {
        link?.invalidate()
        link = nil
        motion?.stop()
        motion = nil
    }

    @objc private func tick() {
        guard canPlay, let config, let motion else { stop(); return }
        if generation != inputGeneration {
            release()
            generation = inputGeneration
        }
        guard let sample = motion.read() else {
            if motion.stalled {
                // Missing stream: never leave automatic throttle or an old
                // steering angle latched. Fall back to the draggable wheel.
                stopMotion()
                release()
                config.draw(.init(), false)
            }
            return
        }
        steering = wheel.update(sample, tuning: config.tuning)
        publish()
    }

    private func publish() {
        guard running, let config else { return }
        let frame = contacts.frame(mode: config.tuning.mode, steering: steering)
        let pad = frame.gamepad(stickPedals: config.tuning.stickPedals)
        if pad != lastPad {
            lastPad = pad
            config.sink.touch(owner: owner, control: config.control, value: pad == GamepadSample() ? nil : pad)
        }
        var drawing = frame
        drawing.steering = (frame.steering * 100).rounded() / 100
        if lastFrame != drawing {
            lastFrame = drawing
            config.draw(drawing, motion != nil)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard canPlay, running, let config else { return }
        if generation != inputGeneration {
            release()
            generation = inputGeneration
        }
        for touch in touches {
            let point = touch.location(in: self)
            if let key = config.layout.hit(point), contacts.begin(ObjectIdentifier(touch), key: key, at: point) {
                BCDTouchHaptic.tap()
            }
        }
        publish()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard canPlay, running, generation == inputGeneration, let config else { return }
        for touch in touches {
            contacts.move(ObjectIdentifier(touch), to: touch.location(in: self),
                          travel: config.layout.travel, tuning: config.tuning)
        }
        publish()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard canPlay, running, generation == inputGeneration else { return }
        for touch in touches where contacts.end(ObjectIdentifier(touch)) {
            wheel.center()
            steering = 0
        }
        publish()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard running else { return }
        for touch in touches { contacts.end(ObjectIdentifier(touch), cancelled: true) }
        if canPlay && generation == inputGeneration { publish() }
        else { stop() }
    }
}
