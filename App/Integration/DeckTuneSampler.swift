// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import SwiftUI

/// The native overlay bit is shared. The frame generation guard owns another
/// bit in WineMetal and remains independent of both of these readers.
@MainActor enum DeckTuneGPU {
    static var hud = false { didSet { update() } }
    static var sampling = false { didSet { update() } }
    private static func update() { madeira_gpu_meter_enable(hud || sampling ? 1 : 0) }
}

@MainActor final class DeckTuneSampler: ObservableObject {
    static let shared = DeckTuneSampler()
    @Published private(set) var banner: String?
    private var run: DeckTuneRun?
    private var game: UUID?
    private var startMode = 0
    private var changed = false
    private var result: DeckTuneSample?
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var window: DeckTuneWindow?
    private var guest = bcd_frame_reader()
    private var made = bcd_frame_reader()
    private var buffer = [UInt64](repeating: 0, count: 512)
    private var cpu: CPUMeter?
    private var top = 0.0, count = 0
    private var gpuTime = 0.0, busy = 0.0
    private var commands: UInt64 = 0
    private let clock: () -> Double
    init(clock: @escaping () -> Double = { bcd_frame_ticks_to_seconds(bcd_frame_now_ticks()) }) {
        self.clock = clock
    }

    func begin(_ run: DeckTuneRun?, entry: LibraryEntry) {
        stop()
        self.run = run
        game = entry.id
        startMode = entry.fpsMode
        changed = false
        result = nil
    }

    func settingChanged() { changed = true }

    var feedback: BCDMenuRow? {
        guard let run, !run.applied.isEmpty, LibraryModel.shared.current == game else { return nil }
        let rejected = run.rejectedByPlayer == true
        let setting = run.fex?.title ?? run.trial?.title ?? "已验证组合"
        return BCDMenuRow(id: "mm.tune.reject", title: "标记本次性能调整有问题",
                          detail: setting + (rejected
                            ? " · 退出后撤回，暂停新试验。本局保持不变。"
                            : " · 遇到画面、声音或操控异常时开启，即使帧率提高也不保留。"),
                          symbol: "exclamationmark.triangle", kind: .toggle(rejected), enabled: true)
    }

    func reject(_ on: Bool) {
        guard feedback != nil else { return }
        run?.rejectedByPlayer = on
    }

    var rejected: Bool { run?.rejectedByPlayer == true }

    var row: BCDMenuRow? {
        guard let run, run.source == .scene, !run.repair, run.blocked == nil,
              LibraryModel.shared.current == game else { return nil }
        let name = run.fex?.title ?? run.trial?.title ?? (run.kept.isEmpty ? "原配置" : "已验证组合")
        let detail: String
        if let result, !result.interrupted {
            detail = "\(name) · \(result.rates)。再次采样将替换本次结果。"
        } else {
            detail = "\(name) · 返回游戏 3 秒后开始，采集 45 秒。请沿同一路线游玩，打开菜单会中断采样。"
        }
        return BCDMenuRow(id: "mm.tune.scene", title: result == nil ? "开始场景采样" : "重新采样",
                          detail: BCDPauseLive.paused ? "请先恢复游戏。" : detail,
                          symbol: "waveform.path.ecg", kind: .action(), enabled: !BCDPauseLive.paused)
    }

    func start() {
        guard row != nil, !BCDPauseLive.paused else { return }
        stop()
        result = nil
        LibraryModel.shared.menu = false
        window = DeckTuneWindow(now: clock())
        guest = bcd_frame_reader_start()
        made = bcd_frame_made_reader_start()
        top = 0
        count = 0
        banner = "3 秒后开始场景采样"
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.interrupt() }
        }
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    func interrupt() {
        guard let window else { return }
        var partial = window.sample()
        partial.interrupted = true
        result = partial
        stop()
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        cpu = nil
        if DeckTuneGPU.sampling { DeckTuneGPU.sampling = false }
        window = nil
        banner = nil
    }

    func tick() {
        let t = clock()
        guard let start = window?.start, LibraryModel.shared.current == game,
              UIApplication.shared.applicationState == .active, !LibraryModel.shared.menu,
              !BCDPauseLive.paused, t - start < 90 else { interrupt(); return }
        if t < start {
            banner = "\(Int(ceil(start - t))) 秒后开始场景采样"
            return
        }
        if cpu == nil {
            cpu = CPUMeter()
            _ = cpu?.sample()
            DeckTuneGPU.sampling = true
            gpuTime = t
            busy = madeira_gpu_meter_busy_seconds()
            commands = madeira_gpu_meter_cmdbufs()
        } else if let reading = cpu?.sample() {
            top += reading.top
            count += 1
        }
        for generated in [false, true] {
            var lost: UInt64 = 0
            repeat {
                let n = generated ? bcd_frame_made_drain(&made, &buffer, UInt32(buffer.count), &lost)
                                  : bcd_frame_ring_drain(&guest, &buffer, UInt32(buffer.count), &lost)
                guard lost == 0 else { interrupt(); return }
                for i in 0..<Int(n) {
                    let time = bcd_frame_ticks_to_seconds(buffer[i])
                    if generated { window?.made(time) }
                    else { window?.ingest(time) }
                }
                if Int(n) < buffer.count { break }
            } while true
        }
        guard let window, !window.interrupted else { interrupt(); return }
        guard window.end != nil else {
            banner = "场景采样 · \(Int(window.seconds)) / 45 秒"
            return
        }
        var sample = window.sample()
        if count > 0 { sample.busiestCore = top / Double(count) }
        if madeira_gpu_meter_cmdbufs() > commands, t > gpuTime {
            let load = (madeira_gpu_meter_busy_seconds() - busy) / (t - gpuTime)
            if load.isFinite { sample.gpu = min(100, max(0, load * 100)) }
        }
        result = sample
        stop()
        banner = "采样完成 · " + sample.rates
        let id = run?.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.run?.id == id, self?.timer == nil { self?.banner = nil }
        }
    }

    /// Called with the recorder's final snapshot, not a log read. Its partial
    /// background summary and other sessions can never substitute for this one.
    func end(_ summary: BCDSessionSummary) -> DeckTuneSample? {
        defer { stop(); game = nil; result = nil; run = nil }
        guard let run, !summary.partial, game == LibraryModel.shared.current else { return nil }
        let mode = Int(ProMotionIntent.supportedMode(startMode))
        let fixed = getenv("MADEIRA_FPS_CAP").flatMap { Int(String(cString: $0)) }
        var cap = BCDHUDRules.cap(fpsMode: mode, frameCap: fixed).map { Int($0) }
        if mode == 0 { cap = min(ProMotionIntent.panelMaxFPS, cap ?? Int.max) }
        var sample: DeckTuneSample
        if run.source == .scene {
            if window != nil { interrupt() }
            guard let result else { return nil }
            sample = result
        } else {
            guard summary.frames > 0 else { return nil }
            sample = DeckTuneSample(source: .session, seconds: summary.activeSeconds, frames: summary.frames,
                                    p99: summary.p99Ms, p999: summary.p999Ms, worst: summary.worstMs,
                                    stalls: summary.stalls, stallSeconds: summary.stallSeconds,
                                    generated: summary.made, thermal: summary.thermalPeak, lowPower: summary.lowPowerSeen)
        }
        sample.thermal = summary.thermalPeak
        sample.lowPower = summary.lowPowerSeen
        sample.peakMB = summary.peakMB
        sample.limitMB = summary.limitMB
        sample.cap = cap
        sample.interrupted = sample.interrupted || changed || startMode != LibraryModel.shared.fpsMode
        return sample
    }
}

struct DeckTuneBanner: View {
    @ObservedObject private var sampler = DeckTuneSampler.shared

    var body: some View {
        if let text = sampler.banner {
            Text(text).font(.caption.bold().monospacedDigit()).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.black.opacity(0.78), in: Capsule())
                .padding(.bottom, 14)
                .allowsHitTesting(false)
        }
    }
}
#endif
