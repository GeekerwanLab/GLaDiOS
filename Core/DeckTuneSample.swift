// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Present intervals from BCDFrameRing. Frame generation has its own counter.
/// Both sources use 1000 / P99 for the low rate, including short hitches but
/// excluding gaps of at least two seconds, just like BCDSessionSummary.
struct DeckTuneSample: Codable, Equatable {
    enum Source: String, Codable, CaseIterable {
        case session, scene
        var title: String { self == .scene ? deckText("指定场景", "Scene") : deckText("整局", "Full session") }
    }

    var source: Source
    var seconds: Double
    var frames: UInt64
    var p99: Double
    var p999: Double?
    var worst: Double
    var stalls: UInt64
    var stallSeconds: Double
    var generated: UInt64
    var cap: Int?
    var thermal: Int
    var lowPower: Bool
    var peakMB: Int?
    var limitMB: Int?
    var gpu: Double?
    var busiestCore: Double?
    var slices: [Double] = []
    var interrupted = false

    var fps: Double { seconds > 0 ? Double(frames) / seconds : 0 }
    var low: Double? { frames >= 100 && p99 > 0 ? 1000 / p99 : nil }
    var low01: Double? {
        guard frames >= 1000, let p999, p999 > 0 else { return nil }
        return 1000 / p999
    }
    var nearCap: Bool {
        guard let cap, cap > 0, generated == 0 else { return false }
        return fps >= Double(cap) * 0.97
    }
    var memoryPressure: Bool {
        guard let peakMB, let limitMB, limitMB > 0 else { return false }
        return Double(peakMB) / Double(limitMB) >= 0.9
    }
    var heat: String {
        switch thermal {
        case 0: deckText("正常", "Normal")
        case 1: deckText("温热", "Warm")
        case 2: deckText("较热", "Hot")
        case 3: deckText("过热", "Critical")
        default: deckText("未知", "Unknown")
        }
    }

    /// A rejected sample can still be informative. Never substitute session
    /// time, generated pictures, a previous run or zero for missing counters.
    var exclusion: String? {
        if interrupted { return DeckTuneReason.interrupted.archived }
        if lowPower { return DeckTuneReason.lowPower.archived }
        if !(0...1).contains(thermal) { return DeckTuneReason.hot.archived }
        if seconds < 45 || frames < 300 || low == nil { return DeckTuneReason.tooShort.archived }
        if !fps.isFinite || !(1...1000).contains(fps) || !(0.1...2000).contains(p99) ||
            !worst.isFinite || worst < 0 || !stallSeconds.isFinite || stallSeconds < 0 {
            return DeckTuneReason.invalidTiming.archived
        }
        if stallSeconds > seconds * 0.25 {
            return DeckTuneReason.frequentStalls.archived
        }
        return nil
    }

    var advice: String {
        if let exclusion { return DeckTuneReason.display(exclusion) }
        if memoryPressure { return deckText("内存峰值接近进程上限。先降低纹理质量或关闭后台程序，再比较帧率。",
                "Peak memory is near the process limit. Lower texture quality or close background apps before comparing FPS.") }
        if nearCap { return deckText("已接近帧率上限。要看性能上限，可在「显示」提高帧率限制，或改看低帧表现。",
                "Near the FPS cap. Raise it in Display to check maximum performance, or compare 1% lows.") }
        if let gpu, gpu >= 90 {
            return deckText("采样期间 GPU 较忙。可对比更低的渲染分辨率或 MetalFX 超分辨率。",
                    "High GPU use. Try a lower render resolution or MetalFX upscaling.")
        }
        if let gpu, gpu < 75, let busiestCore, busiestCore >= 85 {
            return deckText("最忙线程负载较高，GPU 仍有余量。可优先试调度或线程数量。",
                    "One thread was busy while the GPU had capacity. Try changing scheduling or thread count first.")
        }
        if let low, low < fps * 0.60 {
            return deckText("低帧与平均帧率差距较大。可选「稳帧优先」，在相同路线复测卡顿。",
                    "The 1% low is well below average FPS. Choose Steadier FPS and repeat the route to check stutters.")
        }
        return source == .session ? deckText("整局包含启动画面和菜单。可选「指定场景」对比同一段实际游玩。",
                "Full sessions include launch screens and menus. Choose Scene to compare the same section of gameplay.") : deckText("保持同一存档、视角和路线，以便复测。", "Use the same save, camera angle and route for the retest.")
    }
}

/// The user selects one scene from the session menu. Independent reader,
/// bounded storage, no extra code on the present thread and no trace file.
struct DeckTuneWindow {
    static let duration = 45.0
    static let warmUp = 3.0
    static let maxIntervals = 45_000
    let start: Double
    private var last: Double?
    private var gaps: [Double] = []
    private var generated: UInt64 = 0
    private var stalls: UInt64 = 0
    private var stallSeconds = 0.0
    private var worst = 0.0
    private var segmentTime = 0.0
    private var segmentCount = 0
    private var slices: [Double] = []
    private(set) var seconds = 0.0
    private(set) var interrupted = false
    private(set) var end: Double?

    init(now: Double) { start = now + Self.warmUp }

    mutating func ingest(_ tick: Double) {
        guard end == nil, !interrupted, tick.isFinite, tick >= start else { return }
        defer { last = tick }
        guard let last else { return }
        let dt = tick - last
        guard dt > 0, gaps.count < Self.maxIntervals else { interrupted = true; return }
        worst = max(worst, dt)
        if dt >= 2 {
            stalls += 1
            stallSeconds += dt
            return
        }
        gaps.append(dt)
        seconds += dt
        segmentCount += 1
        segmentTime += dt
        if seconds >= Double(slices.count + 1) * 5 {
            slices.append(Double(segmentCount) / segmentTime)
            segmentCount = 0
            segmentTime = 0
        }
        if seconds >= Self.duration { end = tick }
    }

    mutating func made(_ tick: Double) {
        if tick.isFinite && tick >= start && tick <= (end ?? .infinity) { generated += 1 }
    }

    func sample() -> DeckTuneSample {
        let sorted = gaps.sorted()
        func ms(_ fraction: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            return sorted[Int(ceil(fraction * Double(sorted.count))) - 1] * 1000
        }
        return DeckTuneSample(source: .scene, seconds: seconds, frames: UInt64(gaps.count),
                              p99: ms(0.99), p999: gaps.count >= 1000 ? ms(0.999) : nil,
                              worst: worst * 1000, stalls: stalls, stallSeconds: stallSeconds,
                              generated: generated, thermal: 0, lowPower: false, slices: slices,
                              interrupted: interrupted || end == nil)
    }
}
