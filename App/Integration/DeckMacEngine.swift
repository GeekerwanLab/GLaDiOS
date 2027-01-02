// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW && canImport(UIKit)
import Foundation
import Darwin

/// Load exactly one product library from the app's signed Frameworks.
/// The guest is read by the Mac loader, never passed to dyld as an iOS image.
@MainActor final class DeckMacEngine: NSObject {
    struct Pool: @unchecked Sendable {
        let rx: UnsafeMutableRawPointer
        let rw: UnsafeMutableRawPointer
        let length: Int
    }
    private typealias Entry = @convention(c) (UInt32, UnsafePointer<CChar>, UnsafeMutableRawPointer,
                                              UnsafeMutableRawPointer, Int, UnsafePointer<CChar>, Int32) -> Int32
    private typealias TrialEntry = @convention(c) (UInt32, UnsafePointer<CChar>, UnsafeMutableRawPointer,
        UnsafeMutableRawPointer, Int, UnsafePointer<CChar>, UnsafePointer<CChar>, CFDictionary, CFArray, CFDictionary) -> Int32
    private typealias Inspect = @convention(c) (UnsafePointer<CChar>, CFArray) -> Unmanaged<CFDictionary>?
    private typealias Issue = @convention(c) () -> UnsafePointer<CChar>?
    private let issue: Issue
    private(set) var returnIssue: DeckMacTrial.Startup.Issue?
    func missingInterface(for status: Int32) -> String? {
        DeckMacTrial.Startup.interfaceName(for: status, candidate: issue().flatMap { String(validatingUTF8: $0) })
    }
    private let run: Entry
    private let trial: TrialEntry
    private var start: (() -> Void)?
    nonisolated private static var library: URL? {
        Bundle.main.privateFrameworksURL?.appendingPathComponent("libGLaDiOSMac.dylib")
    }
    static var available: Bool {
        guard let file = library, let base = Bundle.main.resourceURL else { return false }
        return [file, base.appendingPathComponent("MacRuntime/absent.json"),
                base.appendingPathComponent("MacRuntime/opt-in.json")].allSatisfy {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    enum Failure: LocalizedError {
        case missing
        var errorDescription: String? { deckText("载入 Mac 运行环境失败，请检查 GLaDiOS 安装和签名。", "Couldn’t load the Mac runtime. Check your GLaDiOS installation and signature.") }
    }

    private init(_ entry: Entry, trial: TrialEntry, issue: Issue) {
        self.issue = issue
        run = entry
        self.trial = trial
        super.init()
    }

    nonisolated static func inspect(_ program: URL, _ supplemental: [String]) throws -> DeckMacTrial.Images {
        guard let file = library, let handle = dlopen(file.path, RTLD_NOW | RTLD_LOCAL) else { throw Failure.missing }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, "DeckMacInspectLibraries") else { throw Failure.missing }
        let inspect = unsafeBitCast(symbol, to: Inspect.self)
        guard let info = inspect(program.path, supplemental as CFArray)?.takeRetainedValue() as NSDictionary?,
              let bytes = info["bytes"] as? Int, let libraries = info["libraries"] as? [String] else {
            throw DeckMacTrial.Failure.dependencies
        }
        return .init(imageBytes: bytes, libraries: libraries)
    }

    // The separate USB lab runtime never exports this entry point.
    typealias BindClient = @convention(c) (CFTypeRef) -> Bool
    static let gameClient: BindClient? = {
        guard let file = library, let handle = dlopen(file.path, RTLD_NOW | RTLD_LOCAL) else { return nil }
        guard let address = dlsym(handle, "DeckBindGameClient") else { dlclose(handle); return nil }
        return unsafeBitCast(address, to: BindClient.self)
    }()

    static func open(packs: DeckMacStream?) throws -> DeckMacEngine {
        guard available, let file = library,
              let handle = dlopen(file.path, RTLD_NOW | RTLD_LOCAL),
              let symbol = dlsym(handle, "DeckMacRun"),
              let issue = dlsym(handle, "DeckMacImportIssue"),
              let trial = dlsym(handle, "DeckMacRunProduct") else { throw Failure.missing }
        if let packs {
            guard let bind = dlsym(handle, "DeckBindSteamPacks"),
                  packs.bind(unsafeBitCast(bind, to: DeckMacStream.Bind.self)) else { throw Failure.missing }
        }
        return DeckMacEngine(unsafeBitCast(symbol, to: Entry.self), trial: unsafeBitCast(trial, to: TrialEntry.self),
                             issue: unsafeBitCast(issue, to: Issue.self))
    }

    func launch(_ id: UInt32, build: UInt32, root: URL, pool: Pool, mode: String, compact: Bool,
                verified: DeckMacTrial.Verified?, player: UUID?, didOpen: @escaping @MainActor () -> Void,
                played: @escaping @MainActor () -> Void,
                report: @escaping @MainActor (DeckMacTrial.Startup.Issue) -> Void) async -> Int32 {
        returnIssue = nil
        let path = root.resolvingSymlinksInPath().path
        return await withCheckedContinuation { result in
            DeckMacSession.usesPlayerMenu = verified?.usesPlayerMenu == true
            start = { [weak self, run, trial, issue] in
                DeckMacSession.firstWindow = didOpen
                defer { DeckMacSession.firstWindow = nil }
                if let verified {
                    let startup = DeckMacTrial.Startup.current
                    let unity = verified.engine == .unity
                    DeckMacSession.separatesTouchHover = unity
                    LogStore.shared.log("[mac] engine=\(verified.engine.rawValue)")
                    startup.begin(id, build: build, issue: unity ? .unity : .interrupted)
                    var monitor = DeckMacTrial.Startup.Monitor()
                    let observation = DeckMacLaunchObservation.shared
                    var recentTimer: Timer?
                    let refresh: @MainActor @Sendable () -> Void = {
                        guard DeckMacSession.openedWindow, DeckMacSession.issueHandler != nil else { return }
                        let help = observation.serviceHelp(blocked: monitor.persistent != nil)
                        DeckMacSession.updateService(help.note, clientPrompt: help.clientPrompt)
                        if observation.claimRecent(blocked: monitor.persistent != nil) { played() }
                    }
                    observation.start(startup, id: id, build: build, player: player, onChange: refresh)
                    DeckMacSession.firstWindow = {
                        observation.opened(keepingIssue: monitor.persistent != nil)
                        DeckMacSession.xbox?.firstPress = observation.controllerPressed
                        refresh()
                        didOpen()
                        let timer = Timer(timeInterval: DeckMacLaunchObservation.recentDelay, repeats: false) { _ in
                            DispatchQueue.main.async(execute: refresh)
                        }
                        recentTimer = timer
                        RunLoop.main.add(timer, forMode: .common)
                    }
                    DeckMacSession.issueHandler = { kind, code in
                        if kind == 11 {
                            LogStore.shared.log("[mac] mono stage=\(code)")
                            if code == 4 && !DeckMacSession.openedWindow {
                                observation.record(.monoLoading)
                            }
                            return
                        }
                        if kind == 9 && code >= 0 {
                            LogStore.shared.log("[mac] managed stage=\(code)")
                            if code == 3 { observation.managedRuntimeReady() }
                            return
                        }
                        if kind == 8 {
                            LogStore.shared.log("[mac] Metal adapter unavailable stage=\(code)")
                            return
                        }
                        if kind == 7 {
                            let name = issue().flatMap { String(validatingUTF8: $0) } ?? "unknown"
                            LogStore.shared.log("[mac] exception category=\(code) interface=\(name)")
                            return
                        }
                        if kind == 3 {
                            LogStore.shared.log("[mac] initialized data pages=\(code)")
                            return
                        }
                        if kind == 13 {
                            LogStore.shared.log("[mac] self-reexec generation=\(code)")
                            return
                        }
                        let previous = monitor.persistent
                        let detected = monitor.failure(kind: kind, code: code)
                        if previous != monitor.persistent { refresh() }
                        guard let issue = detected else { return }
                        LogStore.shared.log("[mac] runtime issue=\(issue.rawValue) code=\(code)")
                        if monitor.persistent != nil || issue == .coreCLR || issue == .coreCodeSpace || !DeckMacSession.openedWindow {
                            observation.record(issue)
                            if !DeckMacSession.openedWindow { report(issue) }
                        }
                    }
                    defer {
                        recentTimer?.invalidate()
                        DeckMacSession.xbox?.firstPress = nil
                        observation.stop()
                        DeckMacSession.issueHandler = nil
                        DeckMacSession.usesUnrealReads = false
                        DeckMacSession.usesLegacyGL = false
                        DeckMacSession.updateService(nil)
                    }
                    DeckMacSession.usesUnrealReads = verified.engine == .unreal
                    let legacyGL = DeckMacGL.enabled(for: id)
                    DeckMacSession.usesLegacyGL = legacyGL
                    if legacyGL { LogStore.shared.log("[mac] legacy-gl=1") }
                    let status = trial(id, path, pool.rx, pool.rw, pool.length, mode,
                                       verified.executable, verified.hashes as CFDictionary,
                                       verified.supplemental as CFArray, verified.managed as CFDictionary)
                    if (!DeckMacSession.openedWindow && [8, 9].contains(status)) ||
                        (status == 11 && self?.missingInterface(for: status) != nil) {
                        observation.record(.interface, onReturn: true)
                    } else if let failure = observation.issueOnReturn(status, monitor: monitor) {
                        self?.returnIssue = failure
                        if failure == .applicationMenu { observation.record(failure, onReturn: true) }
                        LogStore.shared.log("[mac] return issue=\(failure.rawValue)")
                    }
                    result.resume(returning: status)
                } else {
                    DeckMacSession.issueHandler = { kind, code in
                        if kind == 3 {
                            LogStore.shared.log("[mac] initialized data pages=\(code)")
                        }
                    }
                    defer { DeckMacSession.issueHandler = nil }
                    result.resume(returning: run(id, path, pool.rx, pool.rw, pool.length, mode, compact ? 1 : 0))
                }
            }
            perform(#selector(enter), with: nil, afterDelay: 0.05)
        }
    }

    @objc private func enter() {
        let call = start
        start = nil
        call?()
    }
}
#endif
