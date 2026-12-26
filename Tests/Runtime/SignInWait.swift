// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Stand-ins for display-only fields in the native starting screen.
enum BCDSessionTone { case soft, warm }
struct BCDGame: Equatable {}
struct BCDLogLine: Equatable {}

@main struct CheckSteamWait {
    static func main() {
        let pending = ["session-logon-start-result": "1"]
        precondition(BCDDockStart.signingIn(pending))
        precondition(!BCDDockStart.signingIn([:]))
        let slow = BCDStartNote(id: "signin-slow", text: "")
        var page = BCDStartingInfo(game: BCDGame())
        page.canShowDesktop = true
        page.step = .signingIn
        precondition(!page.canStopSignIn)
        page.notes = [slow]
        precondition(page.canStopSignIn)
        for key in ["session-authenticated-online", "session-offline-requested",
                    "session-offline-fallback", "session-offline-logon-result"] {
            var next = pending
            next[key] = "1"
            precondition(!BCDDockStart.signingIn(next))
        }
        for step in BCDStartStep.allCases {
            page.step = step
            precondition(page.canStopSignIn == (step == .signingIn))
        }
        page.step = .signingIn
        page.canShowDesktop = false
        precondition(!page.canStopSignIn)
        page.canShowDesktop = true
        for id in ["offline", "attention"] {
            page.notes = [slow, BCDStartNote(id: id, text: "")]
            precondition(!page.canStopSignIn)
        }
        page.notes = [slow]
        page.failure = "stopped"
        precondition(!page.canStopSignIn)
        page = BCDStartingInfo(game: BCDGame())
        page.step = .installing
        page.notes = [BCDStartNote(id: "restart", text: "")]
        precondition(!page.canRestartInstall)
        page.installRestartDue = true
        for step in BCDStartStep.allCases {
            page.step = step
            precondition(page.canRestartInstall == (step == .installing))
        }
        page.step = .installing
        page.failure = "stopped"
        precondition(!page.canRestartInstall)
        page.failure = nil
        page.notes.append(BCDStartNote(id: "attention", text: ""))
        precondition(!page.canRestartInstall)
        page.notes = []
        precondition(!page.canRestartInstall)
        print("Steam sign-in wait: only pending, slow, unattended sign-in is cancellable")
    }
}
