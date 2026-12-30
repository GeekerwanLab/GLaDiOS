// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

import Foundation

@MainActor private final class WaitingHarness {
    @MainActor final class Alert {
        var afterDismissal: (@MainActor @Sendable () -> Void)?
        var presentingViewController: NSObject? {
            if let action = afterDismissal {
                afterDismissal = nil
                // Change the launch state between scheduling and delivery.
                RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { action() } }
            }
            return nil
        }
    }
    final class Cover {
        var isKeyWindow = true
        var rootViewController: Controller? = Controller()
    }
    final class Controller { var presentedViewController: NSObject? }
    let cover = Cover()
    let alert = Alert()
    weak var quitAlert: Alert?
    var quitPending = false, quitSent = false
    var waitingLong = true, active = true, canceled = false
    var ended = false, presented = false
    var warning: NSObject?
    var refreshes = 0
    func refresh() { refreshes += 1 }

    // Insert the actual launch eligibility and submission methods here.

    func start() {
        precondition(canRequestQuit)
        quitAlert = alert
        submitWaitingQuit()
        submitWaitingQuit()
        precondition(quitPending && WaitingRequests() == 0)
    }

    func invalidate(_ reason: Int) {
        switch reason {
        case 0: break
        case 1...5: WaitingInvalidate(Int32(reason))
        case 6: active = false
        case 7: cover.isKeyWindow = false
        case 8: cover.rootViewController?.presentedViewController = NSObject()
        case 9: presented = true
        case 10: warning = NSObject()
        case 11: ended = true
        case 12: canceled = true
        case 13: waitingLong = false
        case 14: cover.rootViewController = nil
        case 15: WaitingInvalidate(6)
        default: preconditionFailure()
        }
    }
}

@main struct WaitingQuitTest {
    @MainActor static func main() {
        let modes = CommandLine.arguments.dropFirst().map { Int($0)! }
        for mode in modes {
            for reason in 0...(mode == 1 ? 15 : 0) {
                WaitingBegin(Int32(mode))
                let test = WaitingHarness()
                test.alert.afterDismissal = { [weak test] in test?.invalidate(reason) }
                test.start()
                let deadline = Date().addingTimeInterval(3)
                while test.quitPending && Date() < deadline {
                    _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
                }
                precondition(!test.quitPending)
                if reason == 0 {
                    precondition(WaitingRequests() == 1 && test.refreshes == 1 && test.quitSent)
                    precondition(WaitingEnds() == ((1...3).contains(mode) ? 1 : 0))
                } else {
                    precondition(WaitingRequests() == 0 && WaitingEnds() == 0 && !test.quitSent)
                }
            }
        }
        print("PASS: waiting quit, delayed replies, refusal and invalidated requests")
    }
}
