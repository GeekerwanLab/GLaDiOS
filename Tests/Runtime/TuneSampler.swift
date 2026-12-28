// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

struct LibraryEntry { let id = UUID(); var fpsMode = 1 }
final class LibraryModel {
    static let shared = LibraryModel()
    var current: UUID?
    var menu = false
    var fpsMode = 1
}
enum BCDPauseLive { static var paused = false }
enum ProMotionIntent {
    static let panelMaxFPS = 120
    static func supportedMode(_ mode: Int) -> Int32 { Int32(mode) }
}
enum BCDHUDRules {
    static func cap(fpsMode: Int, frameCap: Int?) -> Double? { frameCap.map(Double.init) ?? 60 }
}
struct BCDMenuRow {
    enum Kind { case action(primary: Bool = false), toggle(Bool) }
    let id: String, title: String, detail: String, symbol: String
    let kind: Kind
    let enabled: Bool
}
struct UIApplication {
    enum State { case active, inactive }
    static let willResignActiveNotification = Notification.Name("test.application.inactive")
    static var shared = UIApplication()
    var applicationState = State.active
}
struct CPUMeter {
    func sample() -> (total: Double, top: Double)? { (30, 93) }
}
private var enabled = false
private var time = 100.0
func madeira_gpu_meter_enable(_ active: Int32) { enabled = active != 0 }
func madeira_gpu_meter_cmdbufs() -> UInt64 { UInt64(time * 100) }
func madeira_gpu_meter_busy_seconds() -> Double { time * 0.75 }

@main struct Capture {
    @MainActor static func main() {
        bcd_frame_set_timebase(1, 1)
        unsetenv("MADEIRA_FPS_CAP")
        let sampler = DeckTuneSampler(clock: { time })
        let entry = LibraryEntry()
        LibraryModel.shared.current = entry.id
        let profile = DeckTuneProfile(fingerprint: "sample", resolution: "1280x720", bits: 64, processors: 6,
                                      api: "D3D11", keys: [], cpuOverride: false)
        var search = DeckTuneSearch()
        let session = search.prepare(profile, ask: false, repair: false)
        var summary = BCDSessionSummary()
        summary.frames = 2400
        summary.activeSeconds = 60
        summary.p99Ms = 36
        summary.made = 2000
        summary.peakMB = 3700
        summary.limitMB = 6144
        sampler.begin(nil, entry: entry)
        precondition(sampler.row == nil && sampler.end(summary) == nil)
        sampler.begin(session, entry: entry)
        precondition(sampler.row == nil && sampler.feedback == nil && !enabled)
        let full = sampler.end(summary)
        precondition(full?.fps == 40 && full?.generated == 2000 && full?.peakMB == 3700)
        sampler.begin(session, entry: entry)
        summary.partial = true
        precondition(sampler.end(summary) == nil)
        summary.partial = false
        sampler.begin(session, entry: entry)
        sampler.settingChanged()
        precondition(sampler.end(summary)?.interrupted == true)
        let trial = DeckTuneRun(id: UUID(), profile: profile, kept: [], trial: .park, source: .session,
                                testing: true, repair: false, blocked: nil)
        sampler.begin(trial, entry: entry)
        precondition(sampler.feedback?.id == "mm.tune.reject")
        sampler.reject(true)
        precondition(sampler.rejected)
        sampler.reject(false)
        precondition(!sampler.rejected)
        sampler.reject(true)
        _ = sampler.end(summary)
        precondition(!sampler.rejected && sampler.feedback == nil)
        search.change(.source(.scene))
        let scene = search.prepare(profile, ask: false, repair: false)
        sampler.begin(scene, entry: entry)
        precondition(sampler.row?.enabled == true && sampler.end(summary) == nil)
        sampler.begin(scene, entry: entry)
        BCDPauseLive.paused = true
        precondition(sampler.row?.enabled == false)
        BCDPauseLive.paused = false
        sampler.start()
        precondition(sampler.banner != nil && !enabled)
        var hud = bcd_frame_reader_start()
        let start = time
        for i in 1...100 {
            time = start + Double(i) / 2
            for j in 0..<30 {
                let frame = UInt64((time - 0.5 + Double(j) / 60) * 1e9)
                bcd_frame_ring_push_at(frame)
                if j.isMultiple(of: 2) { bcd_frame_made_push_at(frame) }
            }
            sampler.tick()
            if i == 16 {
                precondition(enabled)
                DeckTuneGPU.hud = true
                DeckTuneGPU.hud = false
                precondition(enabled)
                DeckTuneGPU.hud = true
            }
        }
        var ticks = [UInt64](repeating: 0, count: 4096)
        var lost: UInt64 = 0
        let read = bcd_frame_ring_drain(&hud, &ticks, 4096, &lost)
        precondition(read == 2999 && lost == 0)
        precondition(sampler.banner?.contains(deckText("采样完成", "Sample complete")) == true)
        let measured = sampler.end(summary)!
        precondition(measured.exclusion == nil && measured.source == .scene)
        precondition(abs(measured.fps - 60) < 0.01 && abs((measured.low ?? 0) - 60) < 0.01)
        precondition((1349...1352).contains(measured.generated))
        precondition(measured.busiestCore == 93 && abs((measured.gpu ?? 0) - 75) < 0.01)
        precondition(enabled && !DeckTuneGPU.sampling)
        DeckTuneGPU.hud = false
        precondition(!enabled && sampler.banner == nil && sampler.row == nil)

        for cause in 0...4 {
            sampler.begin(scene, entry: entry)
            sampler.start()
            time += 4
            sampler.tick()
            precondition(enabled)
            switch cause {
            case 0: NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
            case 1: LibraryModel.shared.menu = true
            case 2: BCDPauseLive.paused = true
            case 3: time += 100
            default:
                for j in 0...5000 { bcd_frame_ring_push_at(UInt64(time * 1e9) + UInt64(j)) }
            }
            sampler.tick()
            precondition(!enabled && sampler.end(summary)?.interrupted == true)
            BCDPauseLive.paused = false
            LibraryModel.shared.menu = false
        }
        print("PASS: scene warm-up, guest/made rings, HUD isolation, GPU meter, pause/background/loss and timeout")
    }
}
