// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/// The panel coalesces progress updates. Recheck the owning queue on the main
/// actor before a confirmed resume can close Windows, even if the row is unchanged.
@MainActor enum DeckTransferQueue {
    static func canResume(_ job: BCDDownload) -> Bool {
        #if IDECK_PREVIEW
        // The preview only has the rows provided by the sample store.
        return job.paused || job.failed != nil
        #else
        func matches<State: Equatable>(_ state: State?, paused: State, failed: (String) -> State) -> Bool {
            guard let state else { return false }
            if let reason = job.failed { return !job.paused && state == failed(reason) }
            return job.paused && state == paused
        }

        let key: BCDContentKey
        switch job.store {
        case .steam:
            guard SteamOwnedLibrary.enabled, case .steam(let id)? = BCDLiveID.parse(job.id) else { return false }
            return matches(SteamOwnedLibrary.shared.downloads[id]?.state, paused: .paused, failed: { .failed($0) })
        case .ea:
            guard EALibrary.enabled, let id = BCDLiveStore.eaGame(job.id) else { return false }
            return matches(EALibrary.shared.downloads[id]?.state, paused: .paused, failed: { .failed($0) })
        case .amazon:
            guard AmazonLibrary.enabled, let id = BCDLiveStore.amazonGame(job.id) else { return false }
            return matches(AmazonLibrary.shared.downloads[id]?.state, paused: .paused, failed: { .failed($0) })
        case .gog:
            guard BCDGOG.enabled, let id = BCDLiveStore.gogProduct(job.id) else { return false }
            key = BCDGOG.shared.key(id)
        case .epic:
            guard let id = BCDEpicRules.claimedApp(job.id, enabled: BCDEpic.enabled) else { return false }
            key = BCDEpic.shared.key(id)
        case .local:
            return false
        }
        return matches(BCDContentQueue.shared.job(key)?.state, paused: .paused, failed: { .failed($0) })
        #endif
    }
}
