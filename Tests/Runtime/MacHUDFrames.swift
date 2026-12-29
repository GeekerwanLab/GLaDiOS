// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

@main enum MacHUDFrames {
    static func check(_ frames: [BCDFrameSample], now: Double) {
        let lows = BCDFrameMath.lowsSummary(frames, now: now)
        for mode in [BCDHUDLayout.tune, .report] {
            let actual = readings(frames, now: now, mode: mode)
            precondition(actual.low1 == lows.low1)
            if mode == .report { precondition(actual.low01 == lows.low01) }
            let graph = BCDFrameMath.graph(frames, now: now, count: mode == .tune ? 60 : 120)
            precondition(actual.graph == graph)
            // Also catch a layout starting to use a reading we no longer compute.
            var reference = actual
            reference.graph = graph
            reference.low1 = lows.low1
            reference.low01 = lows.low01
            reference.worstMs = lows.worst
            reference.stutters = lows.stutters
            func plan(_ data: BCDHUDData) -> BCDHUDPlan? {
                BCDHUDRows.plan(layout: mode, custom: BCDHUDCustom(), data: data, width: 375)
            }
            precondition(plan(actual) == plan(reference))
        }
    }

    static func main() {
        for count in [0, 1, 29, 30, 99, 100, 101, 199, 200, 201, 999, 1000, 1001, 1999, 2000, 2001, 7201] {
            // Distinct values expose a one-rank error. Also exercise tied times.
            for duration in [30.0, 60.0] {
                for ties in [false, true] {
                    var samples: [BCDFrameSample] = []
                    for i in 0..<count {
                        let time = 180 - duration + duration * Double(i) / Double(count)
                        let dt = ties ? Double(i % 5 + 1) / 120 : Double(count - i) / 100_000
                        samples.append(BCDFrameSample(t: time, dt: dt))
                    }
                    // DeckMacHUD prunes samples older than one minute before reading.
                    for now in [180.0, 180.0.nextUp] {
                        check(samples.filter { $0.t >= now - 60 }, now: now)
                    }
                }
            }
        }
        // Empty columns, a peak within a column, exact boundaries, and a
        // presentation callback arriving between sampling the clock and draining.
        let edge = 128.25
        let times = [98.25, 99, edge.nextDown, edge, edge.nextUp, 128.4, 128.49, 128.51]
        let samples = zip(times, times.dropFirst()).map { BCDFrameSample(t: $1, dt: $1 - $0) }
        for now in [128.5, 143.25, 158.25, 178.25, 188.5] {
            check(samples.filter { $0.t >= now - 60 }, now: now)
        }
        print("PASS Mac HUD low-frame ranks, thresholds, window edges and rendered plans")
    }
}
