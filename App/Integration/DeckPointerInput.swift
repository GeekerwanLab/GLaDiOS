// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI
import UIKit

/// Preferences are loaded on game entry. Touches never read or write defaults.
@MainActor final class DeckPointerPreferences: ObservableObject {
    static let shared = DeckPointerPreferences()
    @Published private(set) var profile = DeckPointerProfile()
    private let defaults: UserDefaults
    private var key: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        #if IDECK_PREVIEW
        select("preview")
        #endif
    }

    func select(_ game: String?) {
        key = game.map { "GLaDiOS.pointer.v1." + $0 }
        profile = .load(key.flatMap { defaults.data(forKey: $0) })
    }

    func update(_ edit: (inout DeckPointerProfile) -> Void) {
        var next = profile
        edit(&next)
        guard next != profile else { return }
        profile = next
        guard let key else { return }
        if next == DeckPointerProfile() { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: key) }
    }
}

/// The game, native Mac overlay and practice area use this same UIKit adapter.
/// No display link or polling. Timers exist only while waiting for a hold
/// or for the guest to see a one-shot press.
@MainActor final class DeckPointerInput: NSObject {
    private var recognizer = DeckPointerRecognizer<ObjectIdentifier>(.preset(.standard))
    private var timer: Timer?
    private var upTimer: Timer?
    private var pendingUps: [DeckPointerEvent] = []
    private let game: Bool
    private var output: ((DeckPointerEvent) -> Void)?
    private var generation = 0
    var active: Bool { recognizer.active }

    init(game: Bool = true) {
        self.game = game
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    @objc private func interrupted() { cancel() }

    func cancel(deliver: Bool = true) {
        generation &+= 1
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
        if phase == .began {
            flushUps()
            if !active {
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
            if let deadline = recognizer.deadline {
                let delay = max(0, deadline - ProcessInfo.processInfo.systemUptime)
                let hold = Timer(timeInterval: delay, repeats: false) { [weak self] timer in
                    MainActor.assumeIsolated {
                        guard let self, self.timer === timer else { return }
                        self.timer = nil
                        // A modal or pointer lock can take over without a move.
                        guard canContinue?() != false else { self.cancel(); return }
                        self.emit(self.recognizer.hold(at: deadline))
                    }
                }
                timer = hold
                RunLoop.main.add(hold, forMode: .common)
            }
        } else if active {
            // The final coordinate may not have had its own move callback.
            emit(recognizer.move { id in
                touches.first { ObjectIdentifier($0) == id }?.location(in: view)
            })
            if phase == .ended {
                for touch in touches { finish(recognizer.end(ObjectIdentifier(touch), time: touch.timestamp)) }
            }
        }
        if recognizer.deadline == nil {
            timer?.invalidate()
            timer = nil
        }
        if !active && upTimer == nil { output = nil }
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
