// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI
import UIKit

/// Preferences are loaded on game entry. Touches never read or write defaults.
@MainActor final class DeckPointerPreferences: ObservableObject {
    static let shared = DeckPointerPreferences()
    @Published private(set) var profile = DeckPointerProfile()
    /// Set by the rendered sidebar. Both game hosts otherwise pass touches through.
    @Published var sidebarObstacles: [CGRect] = []
    func hitsSidebar(_ point: CGPoint) -> Bool { sidebarObstacles.contains { $0.contains(point) } }
    func turnOrder(in viewport: CGSize) -> CGRect? {
        guard startsInCRPG, profile.style == .crpg || profile.map.sidebar != nil else { return nil }
        return DeckCRPGLayout.turnOrder(in: viewport)
    }
    private let defaults: UserDefaults
    private var key: String?
    private var startsInCRPG = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        #if IDECK_PREVIEW
        select("preview")
        #endif
    }

    func select(_ game: String?) {
        sidebarObstacles = []
        key = game.map { "GLaDiOS.pointer.v1." + $0 }
        startsInCRPG = game == "mac.1086940" || game == "win.1086940"
        let saved = key.flatMap { defaults.data(forKey: $0) }
        var selected = DeckPointerProfile.load(saved)
        if saved == nil && startsInCRPG { selected.style = .crpg }
        profile = selected
    }

    func update(_ edit: (inout DeckPointerProfile) -> Void) {
        var next = profile
        edit(&next)
        guard next != profile else { return }
        profile = next
        guard let key else { return }
        // Original is an explicit opt-out for games that default to touch.
        if !startsInCRPG && next == DeckPointerProfile() { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: key) }
    }
}

/// The game, native Mac overlay and practice area use this same UIKit adapter.
/// No display link or polling. Timers fire only for hold, camera idle and
/// letting the guest see a one-shot press.
@MainActor final class DeckPointerInput: NSObject {
    private var recognizer = DeckPointerRecognizer<ObjectIdentifier>(.preset(.standard))
    private var timer: Timer?
    private var upTimer: Timer?
    private var pendingUps: [DeckPointerEvent] = []
    private let game: Bool
    private var output: ((DeckPointerEvent) -> Void)?
    private var generation = 0
    private var holdRing: CAShapeLayer?
    var active: Bool { recognizer.active }

    init(game: Bool = true) {
        self.game = game
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    @objc private func interrupted() { cancel() }

    // The ring completes when the player can start dragging an item.
    // Delay its appearance so taps and two-finger camera gestures stay clear.
    private func showHold(in view: UIView, at point: CGPoint, until deadline: TimeInterval) {
        let ring = CAShapeLayer()
        ring.bounds = CGRect(x: 0, y: 0, width: 62, height: 62)
        ring.position = point
        ring.path = UIBezierPath(arcCenter: CGPoint(x: 31, y: 31), radius: 29,
                                 startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true).cgPath
        ring.fillColor = nil
        ring.lineWidth = 3
        ring.lineCap = .round
        ring.strokeColor = UIColor(DeckInk.active).cgColor
        ring.shadowOpacity = 0.85
        ring.shadowOffset = .zero
        ring.shadowRadius = 2
        view.layer.addSublayer(ring)
        holdRing = ring
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return }
        let quiet = UIAccessibility.isReduceMotionEnabled
        let duration = quiet ? 0.01 : max(0.01, remaining - 0.13)
        let reveal = CABasicAnimation(keyPath: quiet ? "opacity" : "strokeEnd")
        reveal.fromValue = 0
        reveal.toValue = 1
        reveal.beginTime = ring.convertTime(CACurrentMediaTime(), from: nil) + max(0, remaining - duration)
        reveal.fillMode = .backwards
        reveal.duration = duration
        ring.add(reveal, forKey: "hold")
    }

    private func hideHold() {
        holdRing?.removeFromSuperlayer()
        holdRing = nil
    }

    func cancel(deliver: Bool = true) {
        generation &+= 1
        hideHold()
        timer?.invalidate()
        timer = nil
        let events = recognizer.cancel()
        flushUps(deliver: deliver)
        if deliver { emit(events) }
        output = nil
    }

    func receive(_ touches: Set<UITouch>, phase: UITouch.Phase, in view: UIView, map: DeckPointerMap,
                 canContinue: (@MainActor () -> Bool)? = nil,
                 send: @escaping (DeckPointerEvent) -> Void) {
        if phase == .cancelled || canContinue?() == false { cancel(); return }
        let previousDeadline = recognizer.deadline
        if phase == .began {
            flushUps()
            let first = !active
            if first {
                if recognizer.map != map { recognizer = DeckPointerRecognizer(map) }
                output = send
            }
            // UIKit does not order a Set. Preserve which finger landed first.
            for touch in touches.sorted(by: { a, b in
                if a.timestamp != b.timestamp { return a.timestamp < b.timestamp }
                let p = a.location(in: view), q = b.location(in: view)
                return (p.x, p.y) < (q.x, q.y)
            }) {
                emit(recognizer.begin(ObjectIdentifier(touch), at: touch.location(in: view), time: touch.timestamp))
            }
            // Give the game time to highlight the target before a quick
            // tap. The finger can still slide away or join a camera gesture.
            if game, first, active, touches.count == 1, let touch = touches.first,
               map[.tap].button != nil, map[.hold] == .contextDrag, map[.drag] == .hover {
                emit([.point(touch.location(in: view))])
            }
            if first, recognizer.awaitingContextDrag, let touch = touches.first, let due = recognizer.deadline {
                showHold(in: view, at: touch.location(in: view), until: due)
            }
        } else if active {
            // The final coordinate may not have had its own move callback.
            emit(recognizer.move(time: touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime) { id in
                touches.first { ObjectIdentifier($0) == id }?.location(in: view)
            })
            if phase == .ended {
                for touch in touches { finish(recognizer.end(ObjectIdentifier(touch), time: touch.timestamp)) }
            }
        }
        if holdRing != nil, !recognizer.awaitingContextDrag { hideHold() }
        if recognizer.deadline != previousDeadline { schedule(canContinue) }
        if !active && upTimer == nil { output = nil }
    }

    private func schedule(_ canContinue: (@MainActor () -> Bool)?) {
        guard let deadline = recognizer.deadline else {
            timer?.invalidate()
            timer = nil
            return
        }
        let delay = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        if let timer {
            timer.fireDate = Date(timeIntervalSinceNow: delay)
            return
        }
        let next = Timer(timeInterval: delay, repeats: false) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.timer === timer, let due = self.recognizer.deadline else { return }
                self.timer = nil
                // A modal or pointer lock can take over without a move.
                guard canContinue?() != false else { self.cancel(); return }
                self.emit(self.recognizer.hold(at: max(due, ProcessInfo.processInfo.systemUptime)))
                // A paused item drag still needs to reach the latest slot.
                if self.timer == nil, self.recognizer.deadline != nil { self.schedule(canContinue) }
            }
        }
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    /// A tap can be lost if the game polls between frames and both edges
    /// arrive together. Post the down immediately and briefly sustain only
    /// synthetic taps. A fresh contact or takeover flushes the up first.
    private func finish(_ events: [DeckPointerEvent]) {
        guard game, events.count >= 2, let firstUp = events.firstIndex(where: { event in
            switch event {
            case .button(_, false, _), .key(_, false): true
            default: false
            }
        }), firstUp > 0 else { emit(events); return }
        pendingUps = Array(events[firstUp...])
        let release = Timer(timeInterval: 0.04, repeats: false) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.upTimer === timer else { return }
                self.flushUps()
                if !self.active { self.output = nil }
            }
        }
        upTimer = release
        RunLoop.main.add(release, forMode: .common)
        emit(Array(events[..<firstUp]))
    }

    private func flushUps(deliver: Bool = true) {
        guard let upTimer else { return }
        upTimer.invalidate()
        self.upTimer = nil
        let events = pendingUps
        pendingUps = []
        if deliver { emit(events) }
    }

    private func emit(_ events: [DeckPointerEvent]) {
        // A guest may synchronously close its window in a key or mouse callback.
        let stamp = generation
        for event in events {
            guard generation == stamp else { return }
            output?(event)
        }
    }
}
