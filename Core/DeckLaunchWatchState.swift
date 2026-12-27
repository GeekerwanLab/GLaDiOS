// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import Observation

@MainActor @Observable final class DeckLaunchWatchState {
    struct Request: Equatable {
        let steamID: Int
        let active: Bool
    }

    private var steamID: Int?
    private var generation = 0
    private var check = DeckLaunchProfile()
    private var complete: Bool { check.image == .clear || check.image == .busy }

    func profile(for steamID: Int) -> DeckLaunchProfile {
        self.steamID == steamID ? check : DeckLaunchProfile()
    }

    func refresh(_ request: Request, read: () throws -> Data,
                 sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
        guard !Task.isCancelled, request.steamID != steamID || !complete else { return }
        steamID = request.steamID
        generation += 1
        check = DeckLaunchProfile()
        guard request.active else { return }

        // A cancelled task can resume after a new check of the same game.
        let run = generation
        defer {
            if run == generation, check.image == .measuring { check = DeckLaunchProfile() }
        }

        // Sample both ends of the window with the same ten waits.
        for attempt in 0...10 {
            if attempt > 0 {
                do { try await sleep(.milliseconds(300)) } catch { return }
            }
            guard !Task.isCancelled, run == generation else { return }
            guard let data = try? read(), data.count < 8192 else { continue }
            let next = DeckLaunchProfile(String(decoding: data, as: UTF8.self), steamID: request.steamID)
            guard !Task.isCancelled else { return }
            if next != check { check = next }
            if complete { return }
        }
    }
}
