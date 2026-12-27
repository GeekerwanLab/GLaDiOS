// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import AppKit
import SwiftUI

typealias DeckPress = PlainButtonStyle
enum BCDTouchHaptic { static func tap() {} }

/// The session discards a reported frame if its viewport no longer matches.
@main @MainActor enum PlayBarProbe {
    static func main() {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let store = UserDefaults(suiteName: "PlayBarProbe." + UUID().uuidString)!
        var reports: [(size: CGSize, frame: CGRect)] = []
        let host = NSHostingView(rootView: GeometryReader { geo in
            DeckPlayBar(viewport: geo.size, insets: .init(top: 24, leading: 0, bottom: 20, trailing: 0),
                        visible: false, showsLayouts: true, report: { reports.append((geo.size, $0)) },
                        keyboard: {}, toggleVisible: {}, layouts: {}, edit: {}, menu: {})
        }.defaultAppStorage(store))
        host.sizingOptions = []
        let start = CGSize(width: 834, height: 1210)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: start), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func check(_ size: CGSize, count: Int) -> CGRect {
            window.setContentSize(size)
            let deadline = Date(timeIntervalSinceNow: 2)
            repeat {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            } while reports.count < count && Date() < deadline
            host.layoutSubtreeIfNeeded()
            guard reports.count == count, let last = reports.last, last.size == size else {
                print("Expected \(count) reports through \(size), got \(reports)")
                exit(1)
            }
            return last.frame
        }
        let initial = check(start, count: 1)
        let shorter = CGSize(width: 834, height: 800)
        precondition(check(shorter, count: 2) == initial)
        precondition(check(shorter, count: 2) == initial)
        precondition(check(CGSize(width: 800, height: 800), count: 3) != initial)
        print("Play bar reports each frame or viewport change once")
    }
}
