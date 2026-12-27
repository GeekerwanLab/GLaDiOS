// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Host-only adapters for the restored AutoTune, flags and streaming scanner.
// The fixture uses a private temporary directory and an in-memory defaults domain.
import Foundation

struct LibraryEntry {
    let id = UUID()
    var windowsPath = #"C:\Games\Game\game.exe"#
    var launchWindowsPath: String { windowsPath }
    var desktop: Bool?
    var title = "Fixture"
    var bits = 64
    var resolution = "1280x720"
    var graphicsAPI: String? = "D3D12"
    var programArguments = "--private-value"
    var fpsMode = 1
    var gameConfigText: String?
    var steamAppID: Int?
    var steamStart: String?, steamMetadataInstall: String?, workingDirectory: String?, launchMode: String?
    var steamLaunchOption: Int?, cpuCount: Int?, anisotropyLimit: Int?
    var fastSync: Bool?, semaphoreFastPath: Bool?, reportNVIDIA: Bool?, avx: Bool?, frameGeneration: Bool?
    var reducedX87 = false
}

struct BCDLauncherSpec {
    static var all: [Self] = []
    static let eaApp = Self(entryID: "ea", setupEntryID: "install")
    var launcherOnlyConfig: [String] { ["env.MADEIRA_SC_PA_POOLS = 2", "env.MADEIRA_EA_CEF = 1"] }
    var entryID: String
    var setupEntryID: String
}

enum BCDSteamDesktopLive { static func isSession(_ entry: LibraryEntry) -> Bool { false } }
enum MemoryRights { static let lacking = false, failureNote = "" }
enum WineMonoModel { static let available = true }
enum GameRecommendations { static func followsList(windowsPath: String) -> Bool? { true } }

struct GameProfile {
    let windowsPath: String
    static let directory: URL? = URL(fileURLWithPath: CommandLine.arguments[1])
    var url: URL? { Self.directory?.appendingPathComponent("game.cfg") }
    var text: String { (try? String(contentsOf: url!, encoding: .utf8)) ?? "" }
    var values: [String: String] { MadeiraConfig.parse(text) }
}

enum LibraryPrefs {
    static func avx(_ path: String) -> Bool { false }
    static func wineVCRT(_ path: String) -> Bool { false }
    static func nvidia(_ path: String) -> Bool { false }
    static func stableHash(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    }
}

struct LogStore {
    static let shared = LogStore()
    let logFileURL = GameProfile.directory!.appendingPathComponent("bcd-log.prev.txt")
    enum Level { case normal, error }
    func log(_ text: String, level: Level = .normal) {
        if level == .error { print(text) }
    }
}

@main struct SessionTrial {
    static let entry = LibraryEntry()
    static let path = entry.windowsPath
    static let file = DeckTuneLive.store(path)!
    static let own = "# recommended\r\nsched-hints = 0\r\n"
    static let defaults = UserDefaults.standard

    static func waitForAnalysis() {
        let timeout = Date().addingTimeInterval(10)
        // A normal quit with observation only does not hold the next Play.
        // Its marker is removed after the write even without a pending group.
        func busy() -> Bool {
            AutoTune.analysisPending(path) || FileManager.default.fileExists(atPath: AutoTune.markerURL!.path)
        }
        while busy() && Date() < timeout { Thread.sleep(forTimeInterval: 0.005) }
        precondition(!busy(), "timed out waiting for the session marker")
    }

    static func session(_ fps: Int, expects: [DeckTuneOption], crash: Bool = false, gpuError: Bool = false, rejected: Bool = false,
                        receipts: Bool = true, record: LibraryEntry = entry, loseLog: Bool = false,
                        profile: String = own) throws -> DeckTuneSearch {
        unsetenv("MADEIRA_CFG_GAME")
        let layer = AutoTune.exportLayer(for: record)
        for option in DeckTuneOption.allCases {
            precondition((layer[option.key] == option.value) == expects.contains(option), option.line)
        }
        let prefix = "[bcd] library launch game.exe\nGame is presenting (#1\n[madeira-d3d12] command queue: type 0\n"
        let echoes = expects.map { AutoTune.echo($0.line) }.joined(separator: "\n")
        let lines = expects.map(\.receipt).joined(separator: "\n")
        let data = prefix + echoes + "\n" + (receipts ? lines : "") + "\n" + (gpuError ? "Device error at frame 6\n" : "")
        try Data(data.utf8).write(to: LogStore.shared.logFileURL, options: .atomic)
        AutoTune.sessionBegan(record, remember: true, dockWithoutEntry: false)
        if loseLog { try FileManager.default.removeItem(at: LogStore.shared.logFileURL) }
        precondition(AutoTune.deckRun?.applied == expects)
        if !expects.isEmpty {
            precondition(String(cString: getenv("MADEIRA_CFG_GAME")) == AutoTune.launchURL!.path)
            precondition(layer["sched-hints"] == "0")
        }
        let original = try Data(contentsOf: GameProfile(windowsPath: path).url!)
        precondition(original == Data(profile.utf8))
        AutoTune.deckSample(DeckTuneSample(source: .session, seconds: 60, frames: UInt64(fps * 60),
                                           p99: 1200 / Double(fps), worst: 120, stalls: 0, stallSeconds: 0,
                                           generated: 0, cap: 60, thermal: 0, lowPower: false), rejected: rejected)
        AutoTune.sessionEnded(AutoTuneSessionEnd(quitRequested: !crash, crashStatus: crash ? 0xc0000005 : nil,
                                                 presents: fps * 60, seconds: 90))
        waitForAnalysis()
        precondition(AutoTune.deckRun == nil)
        return try file.load()
    }

    static func receipts() {
        let launch = "[bcd] library launch game.exe\n"
        let profile = DeckTuneProfile(fingerprint: "v1", resolution: "1280x720", bits: 64, processors: 8,
                                      api: nil, keys: [], cpuOverride: false)
        for option in DeckTuneOption.allCases {
            var run = DeckTuneRun(id: UUID(), profile: profile, kept: [], trial: option, source: .session,
                                  testing: true, repair: false, blocked: nil)
            func check(_ text: String) -> Bool {
                let scanner = AutoTuneLogScanner(signals: run.signals)
                for byte in text.utf8 { scanner.feed(Data([byte])) }
                scanner.finish()
                return run.check(scanner.counts[...])
            }
            let echo = AutoTune.echo(option.line) + "\n"
            var applied = echo + option.receipt + "\n"
            if option == .instructions {
                let enabled = option.receipt + "true FRINTTS=false RPRES=false\n"
                let probe = "[WineProc] FEX host feature probe: AFP=0,CSSC=1,MOPS=0\n"
                precondition(!check(launch + echo + enabled))
                precondition(!check(launch + echo + probe + option.receipt + "false FRINTTS=false RPRES=false\n"))
                applied = echo + probe + enabled
            }
            precondition(check(launch + applied))
            precondition(!check(launch + echo))
            precondition(!check(launch + option.receipt))
            precondition(!check(applied + launch + echo))
            if option == .helpers || option == .hints {
                precondition(!check(launch + echo + option.receipt + " refused\n"))
            }
        }
        var baseline = DeckTuneRun(id: UUID(), profile: profile, kept: [], trial: nil, source: .session,
                                   testing: true, repair: false, blocked: nil)
        let scan = AutoTuneLogScanner(signals: baseline.signals)
        scan.feed(Data((launch + String(repeating: "[iOS-xrem] via=section tracker=0\n", count: 128)).utf8))
        scan.finish()
        precondition(baseline.check(scan.counts[...]) && baseline.profile.frequentUnmaps)
    }

    static func lostLogs() throws {
        let base = try session(40, expects: [])
        _ = try file.change(.toggle, expecting: base.revision)
        let before = AutoTune.state(path)
        let first = try session(47, expects: [.submission], loseLog: true)
        let second = try session(40, expects: [], loseLog: true)
        precondition(!AutoTune.analysisPending(path) && AutoTune.state(path) == before)
        precondition(!second.enabled && second.inFlight == nil, "stale inFlight after two missing logs")
        precondition(!first.enabled && first.inFlight == nil && first.kept.isEmpty)
        let on = try file.change(.toggle, expecting: second.revision)
        let reset = try file.change(.restart, expecting: on.revision)
        let scene = try file.change(.source(.scene), expecting: reset.revision)
        precondition(scene.enabled && scene.source == .scene && scene.next == nil)
        AutoTune.reset(path)

        // A recovered marker with no corresponding log must also be released.
        let fresh = try session(40, expects: [])
        _ = try file.change(.toggle, expecting: fresh.revision)
        let layer = AutoTune.exportLayer(for: entry)
        precondition(layer["async-submit"] == "1")
        AutoTune.sessionBegan(entry, remember: true, dockWithoutEntry: false)
        try FileManager.default.removeItem(at: LogStore.shared.logFileURL)
        AutoTune.recoverUnfinishedSession()
        waitForAnalysis()
        let recovered = try file.load()
        precondition(recovered.inFlight == nil && !recovered.enabled && recovered.kept.isEmpty)
        AutoTune.reset(path)
        print("PASS: missing logs release the trial, including consecutive misses and marker recovery")
    }

    static func repairApproval() {
        defaults.setVolatileDomain([AutoTune.globalKey: true, AutoTuneAsk.key: true], forName: UserDefaults.argumentDomain)
        defer { AutoTuneAsk.forget(path) }
        let kept = "env.KEEP = 1", line = "env.FIX = Test? › 暂不"
        var state = AutoTuneState()
        state.status = "trying"
        state.kept = [kept]
        state.candidate = [line]
        let report = AutoTuneReport(outcome: "crashed", stage: 1, seconds: 1, presents: 0,
                                    dock: false, d3d12: false, matched: [], evidence: [])
        let offer = AutoTuneOffer(title: "Fixture", windowsPath: path, report: report, state: state)
        precondition(AutoTuneAsk.asks(offer) && AutoTuneAsk.message(offer).contains(line))
        precondition(AutoTuneAsk.pageStatus([line]).contains(line) && AutoTuneAsk.layer(state, path) == [kept])
        AutoTuneAsk.decline(state, path)
        precondition(AutoTuneAsk.quiet(offer) && AutoTuneAsk.layer(state, path) == [kept])
        AutoTuneAsk.approve(state, path.uppercased())
        precondition(!AutoTuneAsk.asks(offer) && AutoTuneAsk.layer(state, path) == [kept, line])
        precondition(DeckTuneLive.waitingForRepair(state))
        state.candidate = ["env.FIX = 2"]
        precondition(AutoTuneAsk.layer(state, path) == [kept])
        print("PASS: approval releases only the matching repair, performance waits for its result")
    }

    static func main() throws {
        repairApproval()
        defaults.setVolatileDomain([AutoTune.globalKey: true, AutoTuneAsk.key: false], forName: UserDefaults.argumentDomain)
        precondition(AutoTune.enabled)
        receipts()
        var installer = entry
        installer.windowsPath = #"C:\setup.exe"#
        precondition(!DeckTuneLive.eligible(installer))
        installer.windowsPath = #"C:\Steam\steamwebhelper.exe"#
        precondition(!DeckTuneLive.eligible(installer))
        installer.desktop = true
        installer.windowsPath = entry.windowsPath
        precondition(!DeckTuneLive.eligible(installer))
        try launchLimits()
        try Data(own.utf8).write(to: GameProfile(windowsPath: path).url!)
        try preflight()
        try lostLogs()
        var state = try session(40, expects: [])
        precondition(state.baseline?.fps == 40 && !state.enabled)
        precondition(state.next == .submission && !state.candidates.contains(.hints))
        _ = try file.change(.toggle, expecting: state.revision)
        state = try session(46, expects: [.submission])
        precondition(state.confirmation?.option == .submission)
        state = try session(44, expects: [.submission])
        precondition(state.kept == [.submission])
        let previous = AutoTune.state(path)
        precondition(previous.candidate == nil && previous.decided == 0 && previous.kept.isEmpty)
        precondition(previous.best?.evidence.contains { $0.contains("async-submit") } != true)
        state = try session(56, expects: [.submission, .quiet], crash: true)
        precondition(state.hold && state.kept == [.submission] && state.latest?.result == .rejected)
        precondition(AutoTune.state(path) == previous)
        state = try session(43, expects: [.submission])
        precondition(state.latest?.result == .retained)
        var modified = entry
        modified.gameConfigText = "async-submit = 0"
        state = try session(38, expects: [], record: modified)
        precondition(state.kept.isEmpty && state.baseline?.fps == 38 && state.next == .quiet)
        state = try session(55, expects: [.quiet], receipts: false, record: modified)
        precondition(state.latest?.result == .skipped && !state.tried.isEmpty)
        state = try session(55, expects: [.helpers], gpuError: true, record: modified)
        precondition(state.hold && state.latest?.result == .rejected && state.latest?.delta == nil)
        _ = try file.change(.hold, expecting: state.revision)
        let prior = AutoTune.state(path)
        precondition(AutoTune.exportLayer(for: modified, measure: false).isEmpty)
        state = try session(59, expects: [.server], rejected: true, record: modified)
        precondition(state.hold && state.latest?.result == .rejected)
        precondition(state.latest?.reason.contains("你标记") == true && AutoTune.state(path) == prior)
        precondition(!state.report(ask: false).contains("--private-value"))
        let stable = state
        defaults.setVolatileDomain([AutoTune.gamesKey: [path.lowercased(): false]], forName: UserDefaults.argumentDomain)
        precondition(AutoTune.exportLayer(for: modified).isEmpty)
        AutoTune.sessionBegan(modified, remember: true, dockWithoutEntry: false)
        precondition(AutoTune.deckRun == nil)
        let unchanged = try file.load()
        precondition(unchanged == stable)
        AutoTune.reset(path)
        precondition(!FileManager.default.fileExists(atPath: file.url.path))
        precondition(GameProfile(windowsPath: path).text == own)
        print("PASS: AutoTune launch, real log scan, two measurements, isolated rollback, user edits, off, undo")
    }
}
