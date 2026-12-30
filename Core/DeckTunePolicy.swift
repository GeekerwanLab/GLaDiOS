// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Only these fixed settings may reach the temporary launch profile. No
/// arbitrary config strings from reports, logs or the persisted experiment.
enum DeckTuneOption: String, Codable, CaseIterable {
    case submission, quiet, park, mapping, helpers, hints, workers4, workers6, tessellation
    case instructions, server, sections

    var key: String {
        switch self {
        case .submission: "async-submit"
        case .quiet: "quiet-log"
        case .park: "env.MADEIRA_D3D11_QUERY_PARK"
        case .mapping: "env.MADEIRA_D3D9_DIRECT_MAP"
        case .helpers: "env.MADEIRA_ECO_NATIVE"
        case .hints: "sched-hints"
        case .workers4, .workers6: "cpu-count"
        case .tessellation: "dxil-tess-max-factor"
        case .instructions: "env.MADEIRA_FEX_APPLE_FEATURES"
        case .server: "env.MADEIRA_SRV_DIRECT"
        case .sections: "env.MADEIRA_FEX_SECTION_SKIP"
        }
    }
    var value: String {
        switch self {
        case .workers4: "4"
        case .workers6: "6"
        case .tessellation: "2"
        default: "1"
        }
    }
    var line: String { "\(key) = \(value)" }
    var title: String {
        switch self {
        case .submission: deckText("D3D12 异步提交", "D3D12 Asynchronous Submission")
        case .quiet: deckText("精简 D3D12 日志", "Reduced D3D12 Logging")
        case .park: deckText("D3D11 查询等待", "D3D11 Query Wait")
        case .mapping: deckText("D3D9 动态缓冲区直写", "D3D9 Direct Dynamic Buffer Writes")
        case .helpers: deckText("降低辅助线程优先级", "Lower Helper Thread Priority")
        case .hints: deckText("前台调度提示", "Foreground Scheduling Hints")
        case .workers4, .workers6: deckText("向游戏报告 \(value) 个处理器", "Report \(value) Processors to the Game")
        case .tessellation: deckText("轻量曲面细分", "Reduced Tessellation")
        case .instructions: deckText("FEX 原生指令优化", "FEX Native Instructions")
        case .server: deckText("Wine 直接处理请求", "Direct Wine Requests")
        case .sections: deckText("精简数据段卸载", "Faster Data Section Unloading")
        }
    }
    var detail: String {
        switch self {
        case .submission: deckText("让工作线程编码指令，减少游戏线程等待。部分游戏可能出现渲染异常。",
                "Let worker threads encode commands so the game thread waits less. Some games may show rendering errors.")
        case .quiet: deckText("减少着色器编译时的日志开销。诊断信息会减少。",
                "Reduce logging during shader compilation. Fewer diagnostic details will be available.")
        case .park: deckText("频繁查询 GPU 时短暂等待，减少空转。可能增加单次查询延迟。",
                "Wait briefly between frequent GPU queries to reduce spinning. Individual queries may take longer.")
        case .mapping: deckText("让 64 位 DXMT 游戏少复制一次数据。若出现画面错误，请撤回。",
                "Skip one data copy in 64-bit DXMT games. Revert if graphics look wrong.")
        case .helpers: deckText("降低预热和内存维护线程的调度优先级，为游戏线程留出时间。",
                "Lower the priority of warmup and memory maintenance threads to give game threads more time.")
        case .hints: deckText("请求系统优先响应前台游戏，可能增加耗电。系统可以拒绝请求。",
                "Ask the system to prioritize the foreground game. This can use more power. The system may decline.")
        case .workers4, .workers6: deckText("部分游戏据此缩小线程池，缓解线程争用。不会禁用物理核心，可能降低并行度。",
                "Some games use smaller thread pools, reducing contention. Physical cores stay active, but parallelism may decrease.")
        case .tessellation: deckText("把部分 D3D12 管线的细分上限从 3 降至 2，几何细节可能减少。",
                "Lower the tessellation limit from 3 to 2 in some D3D12 pipelines. This may reduce geometric detail.")
        case .instructions: deckText("让 64 位转译器使用设备已确认支持的可选指令，减少部分运算的指令数。",
                "Let the 64-bit translator use optional instructions the device supports to shorten some operations.")
        case .server: deckText("让调用线程直接处理简单的 Wine 请求，减少线程切换。锁竞争较多时可能变慢。",
                "Handle simple Wine requests on the calling thread to reduce context switches. Lock contention can slow this down.")
        case .sections: deckText("上次记录了大量内存映射卸载。对从未执行过的数据段，减少转译缓存检查。",
                "The last run unmapped many memory regions. Reduce translation cache checks for data sections that never executed.")
        }
    }

    /// In addition to the game's config echo, check the consumer where
    /// the runtime exposes one. An untouched code path earns no credit.
    var receipt: String {
        switch self {
        case .submission: "[madeira-d3d12] ml1120 async-submit = 1 ("
        case .quiet: "[madeira-d3d12] quiet-log = 1:"
        case .park: "[query-park] madeira-bcd: D3D11 event-query parking on"
        case .mapping: "[WineProc] MADEIRA_D3D9_X64=dxmt: d3d9.dll -> d3d9-dxmt.dll"
        case .helpers: "[eco-native] madeira-bcd"
        case .hints: "[sched] hints given: activity"
        case .workers4, .workers6: "[madeira] ml1122 cpu-count override: reporting \(value) processors"
        case .tessellation: "[madeira-d3d12] DXIL tessellation factor cap: 2 for pipelines"
        case .instructions: "FEX: apple-features-v1 madeira-bcd CSSC="
        case .server: "[srv-direct] on (level 1):"
        case .sections: "[iOS-xrem] via=section-data #"
        }
    }
}

struct DeckTuneProfile: Codable, Equatable {
    enum API: String, Codable {
        case dx9 = "D3D9", dx11 = "D3D11", dx12 = "D3D12", other = "其他"
        var title: String { self == .other ? deckText(rawValue, "Other") : rawValue }
        init(_ name: String?) {
            let label = (name ?? "").lowercased().replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "direct3d", with: "d3d").replacingOccurrences(of: "directx", with: "dx")
            let tokens = label.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            if tokens.contains("d3d12") || tokens.contains("dx12") { self = .dx12 }
            else if tokens.contains("d3d11") || tokens.contains("dx11") { self = .dx11 }
            else if tokens.contains("d3d9") || tokens.contains("dx9") { self = .dx9 }
            else { self = .other }
        }
    }

    let fingerprint: String
    let resolution: String
    let bits: Int
    let processors: Int
    let detected: API
    let protected: Set<DeckTuneOption>
    // A saved entry in the menu may still lack temporary launch overrides.
    // Compare its translator separately from the full launch fingerprint.
    var translatorIdentity: String?
    var observedDX12 = false
    var dxmt9 = false
    var appleFeatures = false
    var frequentUnmaps = false
    var api: API { observedDX12 ? .dx12 : detected }

    init(fingerprint: String, resolution: String, bits: Int, processors: Int, api: String?,
         keys: Set<String>, cpuOverride: Bool) {
        self.fingerprint = fingerprint
        self.resolution = resolution
        self.bits = bits
        self.processors = processors
        detected = API(api)
        let taken = Set(keys.map { $0.lowercased() })
        protected = Set(DeckTuneOption.allCases.filter { option in
            if taken.contains(option.key.lowercased()) { return true }
            if option.key == "cpu-count" { return cpuOverride || taken.contains("env.madeira_cpu_count") }
            if option == .instructions {
                return taken.contains("env.fex_hostfeatures") || taken.contains("env.fex_madeira_hostprobe")
            }
            if option == .sections { return taken.contains("env.fex_smcchecks") }
            return false
        })
    }

    var supported: [DeckTuneOption] {
        var list: [DeckTuneOption] = []
        if observedDX12 { list += [.submission, .quiet, .tessellation] }
        if api == .dx11 { list.append(.park) }
        if api == .dx9 && bits == 64 && dxmt9 { list.append(.mapping) }
        if frequentUnmaps { list.append(.sections) }
        if appleFeatures && bits == 64 { list.append(.instructions) }
        list += [.helpers, .hints, .server]
        if processors > 6 { list.append(.workers6) }
        if processors > 4 { list.append(.workers4) }
        return list
    }
}

enum DeckTuneGoal: String, CaseIterable, Codable {
    case balanced, speed, smooth
    var title: String {
        switch self {
        case .balanced: deckText("均衡", "Balanced")
        case .speed: deckText("帧率优先", "Higher FPS")
        case .smooth: deckText("稳帧优先", "Steadier FPS")
        }
    }
    var detail: String {
        switch self {
        case .balanced: deckText("平均帧率与低帧各占一半，综合提升至少 5%。",
                "Weight average FPS and 1% low equally. Require at least 5% combined improvement.")
        case .speed: deckText("平均帧率至少提高 5%，低帧降幅不超过 5%。",
                "Raise average FPS by at least 5% with no more than a 5% drop in 1% low.")
        case .smooth: deckText("低帧至少提高 8%，平均帧率降幅不超过 4%。",
                "Raise 1% low by at least 8% with no more than a 4% drop in average FPS.")
        }
    }

    enum Verdict: Equatable {
        case improved, reject(String), incomparable(String)
    }

    func compare(_ test: DeckTuneSample, to base: DeckTuneSample) -> Verdict {
        if let reason = test.exclusion ?? base.exclusion { return .incomparable(reason) }
        guard test.source == base.source, let low = test.low, let before = base.low,
              test.cap == base.cap, (test.generated > 0) == (base.generated > 0) else {
            return .incomparable(DeckTuneReason.differentSettings.archived)
        }
        if max(test.seconds, base.seconds) > min(test.seconds, base.seconds) * 2 {
            return .incomparable(DeckTuneReason.differentDurations.archived)
        }
        let average = test.fps / base.fps
        let tail = low / before
        // Two rates, their ratio and (for balanced) a mean can round an
        // exact boundary outwards. Limit slack to four ULPs at that boundary.
        func minimum(_ bound: Double) -> Double { bound - 4 * bound.ulp }
        func maximum(_ bound: Double) -> Double { bound + 4 * bound.ulp }
        if test.stallSeconds / test.seconds > maximum(base.stallSeconds / base.seconds + 0.04) {
            return .reject(DeckTuneReason.longerStalls.archived)
        }
        if test.memoryPressure && !base.memoryPressure,
           let peak = test.peakMB, let old = base.peakMB, Double(peak) > maximum(Double(old) * 1.08) {
            return .reject(DeckTuneReason.peakMemory.archived)
        }
        switch self {
        case .balanced:
            guard min(average, tail) >= minimum(0.97) else { return .reject(DeckTuneReason.regression.archived) }
            guard (average + tail) / 2 >= minimum(1.05) else { return .reject(DeckTuneReason.smallGain.archived) }
        case .speed:
            guard tail >= minimum(0.95) else { return .reject(DeckTuneReason.lowFell.archived) }
            guard average >= minimum(1.05) else { return .reject(DeckTuneReason.smallAverageGain.archived) }
        case .smooth:
            guard average >= minimum(0.96) else { return .reject(DeckTuneReason.averageFell.archived) }
            guard tail >= minimum(1.08) else { return .reject(DeckTuneReason.smallLowGain.archived) }
        }
        return .improved
    }
}
