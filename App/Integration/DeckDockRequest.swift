// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
/// A new Play can replace a stalled request after the launch gate expires.
/// Both preflight stages and the deferred JIT callback belong to the same Play.
@MainActor final class DeckDockRequest {
    private static weak var current: DeckDockRequest?
    private static var pending = 0
    private static var deferredLaunch: (@MainActor () -> Void)?
    private let sessions = LibraryModel.sessionsThisRun

    init() { Self.current = self }

    // Mac checks can finish before the next Dock callback and do not advance
    // sessionsThisRun. Once accepted they own Play, even if preparation fails.
    static func supersede() {
        guard current != nil else { return }
        current = nil
        deferredLaunch = nil
        DockStartScreen.launchGate.end()
    }

    // While the previous transfer owns Steam, a cloud check would report no
    // conflicts and an uncached launch option would fall back to index zero.
    // Reserve Play now, then re-enter through all the normal checks once free.
    static func canCheckSteam(now: Double, retry: @escaping @MainActor () -> Void) -> Bool {
        // An accepted selection also replaces an older options lookup when
        // the new selection stops at a cloud prompt.
        supersede()
        guard preparingSteam else { return true }
        let request = DeckDockRequest()
        DockStartScreen.launchGate.begin(now: now)
        deferredLaunch = {
            guard request.resumeIfCurrent() else { return }
            DockStartScreen.launchGate.end()
            retry()
        }
        return false
    }

    func resumeIfCurrent() -> Bool {
        guard Self.current === self else { return false }
        // A local Play can start outside the Dock gate, even before the wait
        // expires. End our own gate without failing that session's JIT lease.
        guard LibraryModel.sessionsThisRun == sessions, !DeckMacPlayer.running else {
            DockStartScreen.launchGate.end()
            return false
        }
        return true
    }

    // Downloads and foreground callbacks reconcile the session before the
    // connection gate sets heldForDock. Keep the pause through both waits.
    static var preparingSteam: Bool { pending > 0 }

    func prepareSteam() async -> Bool {
        Self.pending += 1
        await SteamOwnedLibrary.shared.prepareDock()
        Self.pending -= 1
        if resumeIfCurrent() { return true }

        // A replacement can stop at the options, installer or JIT prompt.
        // The last waiter returns the shared hold unless a Dock session took it.
        if !Self.preparingSteam {
            let retry = Self.deferredLaunch
            Self.deferredLaunch = nil
            guard !DockStartScreen.shared.active else { return false }
            SteamOwnedLibrary.shared.dockEnded()
            // A validation failure may already have released the hold while
            // this wait still kept the session paused.
            SteamOwnedLibrary.shared.reconcileSession()
            retry?()
        }
        return false
    }
}
#endif
