// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit
import Darwin

extension SteamMacCheck {
    @MainActor static func testSourceRecovery() async throws {
        await MacLaunchFailure.test()
        try await testClientEvents()
        typealias F = DeckMacTrial.Failure
        let cases: [(Error,F)] = [
            (URLError(.timedOut), .connection),
            (SteamError.connectionTimeout, .connection),
            (SteamError.transportFailed(domain: NSURLErrorDomain, code: -1009), .connection),
            (SteamError.transportFailed(domain: NSURLErrorDomain, code: -1202), .secureConnection),
            (URLError(.secureConnectionFailed), .secureConnection),
            (URLError(.serverCertificateNotYetValid), .secureConnection),
            (SteamError.transportFailed(domain: "other", code: -1202), .source),
            (SteamError.transportFailed(domain: "other", code: -1009), .source),
            (SteamError.logonDenied(5), .session), (SteamError.authSessionExpired, .session),
            (SteamError.depotKeyNotFound(55), .license), (SteamError.contentRefused(401), .source),
            (SteamError.rateLimited, .rateLimit), (F.integrity, .integrity), (F.changed, .changed)
        ]
        for (error, expected) in cases {
            var lookups = 0, retries = 0
            do {
                try await DeckMacTrial.lookup { retries += 1 } request: {
                    lookups += 1
                    throw error
                }
                preconditionFailure("unexpected successful lookup")
            } catch let actual as F {
                precondition(actual == expected && lookups == (expected == .connection ? 2 : 1) && retries == lookups - 1)
            }
        }
        var calls = 0
        let result = try await DeckMacTrial.lookup {} request: {
            calls += 1
            if calls == 1 { throw URLError(.networkConnectionLost) }
            return 17
        }
        precondition(result == 17 && calls == 2)
        do {
            try await DeckMacTrial.lookup { preconditionFailure("cancelled lookup retried") } request: {
                throw CancellationError()
            }
            preconditionFailure("cancelled lookup succeeded")
        } catch is CancellationError {}
        print("Steam Mac: one connection retry, cancellation, login, entitlement and certificate failures passed")
    }

    @MainActor private static func testClientEvents() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let launch = DeckMacLaunchObservation.shared
        let startup = DeckMacTrial.Startup(directory: folder)
        func worker(_ result: Int32, service: Int32 = 5) {
            // A real worker must finish without a synchronous hop to the
            // blocked UI. Check the marker before any queued refresh runs.
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                precondition(!Thread.isMainThread)
                DeckMacLaunchObservation.observe(service, result: result)
                done.signal()
            }
            precondition(done.wait(timeout: .now() + 3) == .success)
        }
        func drainMainQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        var observed: [Bool] = []
        let refresh: @MainActor @Sendable () -> Void = { observed.append(launch.clientPrompt) }
        let end = 10 + DeckMacLaunchObservation.recentDelay
        startup.begin(61, build: 103)
        launch.start(startup, id: 61, build: 103)
        launch.record(.codeSpace)
        precondition(launch.pendingRuntimeIssue == .codeSpace)
        worker(-27, service: 7)
        launch.record(.codeSpace)
        precondition(launch.pendingRuntimeIssue == .coreCLR)
        worker(1, service: 7)
        precondition(launch.pendingRuntimeIssue == .coreCLR)
        launch.managedRuntimeReady()
        precondition(launch.pendingRuntimeIssue == nil)
        launch.record(.coreCodeSpace)
        precondition(launch.pendingRuntimeIssue == .coreCodeSpace)
        launch.opened(at: 10)
        precondition(launch.pendingRuntimeIssue == nil && !launch.claimRecent(blocked: false, at: end))
        worker(0, service: 7)
        precondition(startup.lastIssue(61, build: 103) == nil && launch.claimRecent(blocked: false, at: end))
        launch.stop()
        worker(-27, service: 7)
        precondition(startup.lastIssue(61, build: 103) == nil)
        for opened in [true, false] {
            startup.begin(61, build: 103)
            launch.start(startup, id: 61, build: 103)
            if opened { launch.opened(at: 10) }
            startup.begin(61, build: 104, issue: .unity)
            worker(-27, service: 7)
            precondition(startup.lastIssue(61, build: 104) == .unity)
            precondition(!launch.claimRecent(blocked: false, at: end))
            worker(0, service: 7)
            launch.stop()
            precondition(startup.lastIssue(61, build: 104) == .unity)
        }
        startup.finish(61)
        for fromWorker in [false, true] {
            func check(_ result: Int32) {
                if fromWorker { worker(result) }
                else { DeckMacLaunchObservation.observe(5, result: result) }
            }
            observed = []
            startup.begin(60, build: 101)
            launch.start(startup, id: 60, build: 101, onChange: refresh)
            launch.opened(at: 10)
            precondition(!launch.claimRecent(blocked: false, at: end - 0.001))
            check(0)
            check(0)
            check(-1)
            precondition(launch.clientPrompt && !launch.claimRecent(blocked: false, at: end))
            let help = launch.serviceHelp(blocked: false)
            guard help.clientPrompt, let prompt = help.note else { preconditionFailure() }
            precondition(prompt.contains(deckText("松开摇杆和按键", "release the sticks and buttons")))
            precondition(prompt.contains(deckText("显示虚拟手柄", "Show Virtual Controller")))
            precondition(prompt.contains(deckText("普通版", "standard version")))
            precondition(prompt.contains(deckText("重装游戏", "reinstalling the game")))
            let blocked = launch.serviceHelp(blocked: true)
            precondition(!blocked.clientPrompt && blocked.note == nil)
            precondition(startup.lastIssue(60, build: 101) == .steamClient)
            await drainMainQueue()
            precondition(observed == [true])
            check(1)
            precondition(!launch.clientPrompt && startup.lastIssue(60, build: 101) == nil)
            await drainMainQueue()
            precondition(observed == [true, false])
            precondition(launch.claimRecent(blocked: false, at: end))
            precondition(!launch.claimRecent(blocked: false, at: end + 1))
            launch.stop()
        }

        let sultan = UUID()
        launch.start(startup, id: 3117820, build: 25901963, player: sultan)
        DeckMacLaunchObservation.observe(1, result: 0)
        launch.opened(at: 10)
        let local = launch.serviceHelp(blocked: false)
        precondition(local.note?.contains(deckText("单人模式", "Single-player mode")) == true)
        precondition(!local.clientPrompt && !launch.checkingMenu && !launch.clientPrompt)
        precondition(launch.claimRecent(blocked: false, at: end))
        launch.disconnected(sultan)
        let disconnected = launch.serviceHelp(blocked: false)
        precondition(disconnected.note?.contains(deckText("会话已中断", "session on this device ended")) == true)
        precondition(disconnected.note?.contains(deckText("存档功能可能不可用", "Saving may be unavailable")) == true)
        precondition(!disconnected.clientPrompt)
        launch.stop()
        launch.start(startup, id: 3117820, build: 25901963)
        launch.disconnected(sultan)
        DeckMacLaunchObservation.observe(1, result: 0)
        launch.opened(at: 10)
        precondition(launch.serviceHelp(blocked: false).note == nil)
        launch.stop()

        let control = UUID()
        for build: UInt32 in [21225456, 21225457] {
            launch.start(startup, id: 870780, build: build, player: control)
            DeckMacLaunchObservation.observe(1, result: 0)
            precondition(launch.serviceHelp(blocked: false).note == nil)
            launch.opened(at: 10)
            let help = launch.serviceHelp(blocked: false)
            precondition(!help.clientPrompt)
            precondition(help.note?.contains("MENU_EULA_TEXT") == (build == 21225456))
            precondition(help.note?.contains(deckText("心灵杀手 2", "Alan Wake 2")) == (build == 21225456))
            launch.disconnected(control)
            precondition(launch.serviceHelp(blocked: false).note?.contains("MENU_EULA_TEXT") == false)
            launch.stop()
        }

        let dave = UUID()
        launch.start(startup, id: 1868140, build: 27054572, player: dave)
        launch.disconnected(sultan)
        DeckMacLaunchObservation.observe(1, result: 0)
        precondition(launch.serviceHelp(blocked: false).note == nil)
        launch.opened(at: 12)
        let help = launch.serviceHelp(blocked: false)
        precondition(!help.clientPrompt && !launch.checkingMenu)
        precondition(help.note?.contains("GLaDiOS/MacSaves") == true)
        precondition(help.note?.contains(deckText("使用键鼠映射时", "With Keyboard and Mouse")) == true)
        precondition(help.note?.contains(deckText("左摇杆", "left stick")) == true)
        precondition(help.note?.contains(deckText("空格", "Space")) == true)
        precondition(help.note?.contains(deckText("按住 Y，直到「潜水」提示消失", "hold Y until the Dive prompt disappears")) == true)
        precondition(help.note?.contains(deckText("不会上传", "uploads")) == true)
        precondition(DeckMacTrial.Failure.saveStorage.localizedDescription.contains("GLaDiOS/MacSaves"))
        precondition(DeckMacTrial.Failure.saveStorage.localizedDescription.contains(deckText("原存档", "original saves")))
        launch.stop()

        // Reusing the same app, build and observer must not revive a
        // previous client's disconnect or a queued refresh after exit.
        for status: Int32 in [0, 2] {
            let current = UUID()
            observed = []
            startup.begin(1868140, build: 27054572, issue: .unity)
            launch.start(startup, id: 1868140, build: 27054572, player: current, onChange: refresh)
            launch.disconnected(dave)
            DeckMacLaunchObservation.observe(1, result: 0)
            launch.opened()
            precondition(launch.serviceHelp(blocked: false).note?.contains("GLaDiOS/MacSaves") == true)
            DeckMacLaunchObservation.observe(4, result: 1)
            DeckMacLaunchObservation.observe(3, result: status)
            worker(0)
            launch.disconnected(current)
            launch.record(.monoLoading)
            DeckMacLaunchObservation.observe(1, result: 2)
            DeckMacLaunchObservation.observe(3, result: 2)
            await drainMainQueue()
            precondition(observed.isEmpty && !launch.claimRecent(blocked: false))
            precondition(launch.serviceHelp(blocked: false).note == nil && !launch.clientPrompt)
            precondition(startup.lastIssue(1868140, build: 27054572) == nil)
            launch.stop()
        }
        startup.begin(1868140, build: 27054572, issue: .unity)
        launch.start(startup, id: 1868140, build: 27054572, player: UUID())
        DeckMacLaunchObservation.observe(3, result: 2)
        launch.opened()
        worker(0)
        precondition(startup.lastIssue(1868140, build: 27054572) == .unity)
        launch.record(.applicationMenu, onReturn: true)
        precondition(startup.lastIssue(1868140, build: 27054572) == .applicationMenu)
        launch.stop()
        startup.finish(1868140)
        print("Steam Mac: scoped player revocation, late callbacks, first exit and final status passed")

        // An explicitly armed USB menu check is never play. A later
        // ordinary launch of the same game starts with normal policy.
        launch.start(startup, id: 63, build: 105)
        DeckMacLaunchObservation.observe(6, result: 1)
        precondition(!launch.checkingMenu && !launch.clientPrompt)
        launch.opened(at: 10)
        precondition(launch.checkingMenu && !launch.clientPrompt)
        DeckMacLaunchObservation.observe(4, result: 1)
        precondition(!launch.claimRecent(blocked: false, at: end + 100))
        let menuHelp = launch.serviceHelp(blocked: false)
        precondition(menuHelp.clientPrompt && menuHelp.note?.contains("USB") == true)
        for result: Int32 in [0, 1] {
            DeckMacLaunchObservation.observe(5, result: result)
            precondition(launch.clientPrompt == (result == 0))
            let help = launch.serviceHelp(blocked: false)
            precondition(help.clientPrompt && help.note == menuHelp.note)
            precondition(!launch.claimRecent(blocked: false, at: end + 100))
        }
        launch.stop()
        launch.start(startup, id: 63, build: 105)
        launch.opened(at: 10)
        DeckMacLaunchObservation.observe(6, result: 1)
        precondition(!launch.checkingMenu && !launch.clientPrompt)
        precondition(launch.serviceHelp(blocked: false).note == nil && launch.claimRecent(blocked: false, at: end))
        launch.stop()

        // Uppercase is failure, lowercase is recovery. N = native init,
        // C = client discovery. Insert visibility and first press at each
        // legal position, including a launch that never reached a window.
        func sequence(_ order: [Character], reason: Int32, window: Int, press: Int) {
            startup.begin(62, build: 105)
            launch.start(startup, id: 62, build: 105)
            for index in 0...order.count {
                if index == window { launch.opened() }
                if index == press { DeckMacLaunchObservation.observe(4, result: 1) }
                guard index < order.count else { break }
                switch order[index] {
                case "N": DeckMacLaunchObservation.observe(1, result: reason)
                case "n": DeckMacLaunchObservation.observe(1, result: 0)
                case "C": DeckMacLaunchObservation.observe(5, result: 0)
                case "c": DeckMacLaunchObservation.observe(5, result: 1)
                default: preconditionFailure()
                }
            }
            let opened = window <= order.count
            precondition(!launch.clientPrompt && launch.serviceHelp(blocked: false).note == nil)
            precondition(launch.claimRecent(blocked: false) == opened)
            launch.stop()
            let expected: DeckMacTrial.Startup.Issue? = opened ? nil : .interrupted
            precondition(startup.lastIssue(62, build: 105) == expected, "stale recovered launch hint")
        }
        for reason: Int32 in [1, 2, 3] {
            for order in ["NnCc", "NCnc", "NCcn", "CNnc", "CNcn", "CcNn"] {
                for window in 0...order.count {
                    for press in window...order.count {
                        sequence(Array(order), reason: reason, window: window, press: press)
                    }
                }
                sequence(Array(order), reason: reason, window: .max, press: .max)
            }
        }

        // A partial recovery before the window still needs its own hint.
        startup.begin(62, build: 106)
        launch.start(startup, id: 62, build: 106)
        worker(0)
        DeckMacLaunchObservation.observe(1, result: 1)
        worker(1)
        precondition(startup.lastIssue(62, build: 106) == .steamInit)
        launch.opened()
        precondition(startup.lastIssue(62, build: 106) == nil && launch.serviceHelp(blocked: false).note != nil)
        DeckMacLaunchObservation.observe(3, result: 2)
        precondition(startup.lastIssue(62, build: 106) == .steamInit)
        launch.stop()
        startup.begin(62, build: 107, issue: .managedEntry)
        launch.start(startup, id: 62, build: 107)
        worker(0)
        DeckMacLaunchObservation.observe(1, result: 2)
        launch.opened()
        worker(1)
        DeckMacLaunchObservation.observe(1, result: 0)
        precondition(startup.lastIssue(62, build: 107) == .managedEntry)
        launch.stop()
        startup.begin(62, build: 108)
        launch.start(startup, id: 62, build: 108)
        startup.begin(62, build: 109, issue: .unity)
        worker(0)
        launch.opened()
        worker(1)
        precondition(startup.lastIssue(62, build: 109) == .unity)
        launch.stop()

        startup.begin(60, build: 102, issue: .unity)
        launch.start(startup, id: 60, build: 102)
        worker(0)
        launch.record(.monoLoading)
        precondition(startup.lastIssue(60, build: 102) == .steamClient)
        worker(1)
        precondition(startup.lastIssue(60, build: 102) == .unity)
        worker(0)
        launch.opened()
        precondition(launch.clientPrompt && startup.lastIssue(60, build: 102) == .steamClient)
        launch.record(.managedEntry)
        worker(1)
        precondition(startup.lastIssue(60, build: 102) == .managedEntry)
        launch.stop()

        // A fast exit must persist the result even if that launch never
        // drained its UI queue. Reusing the observer must not revive it.
        observed = []
        // The engine records the current build before registering the observer.
        startup.begin(60, build: 103)
        launch.start(startup, id: 60, build: 103, onChange: refresh)
        launch.opened()
        worker(0)
        DeckMacLaunchObservation.observe(4, result: 1)
        precondition(!launch.claimRecent(blocked: false))
        DeckMacLaunchObservation.observe(3, result: 2)
        launch.stop()
        worker(1)
        precondition(startup.lastIssue(60, build: 103) == .steamClient)
        launch.start(startup, id: 61, build: 104, onChange: refresh)
        launch.opened()
        await drainMainQueue()
        precondition(observed.isEmpty && !launch.clientPrompt)
        worker(0)
        worker(1)
        await drainMainQueue()
        precondition(observed == [false])
        // A native Steamworks hint alone does not change touch ownership.
        DeckMacLaunchObservation.observe(1, result: 2)
        let missing = launch.serviceHelp(blocked: false)
        let notFound = deckText("未找到桌面 Steam 客户端", "couldn’t find the Steam desktop client")
        precondition(!missing.clientPrompt && missing.note?.contains(notFound) == true)
        precondition(missing.note?.contains(deckText("显示虚拟手柄", "Show Virtual Controller")) == true)
        DeckMacLaunchObservation.observe(1, result: 1)
        let generic = launch.serviceHelp(blocked: false)
        precondition(!generic.clientPrompt && generic.note?.contains(notFound) == false)
        precondition(generic.note?.contains(deckText("继续单机游玩", "play offline")) == true)
        DeckMacLaunchObservation.observe(4, result: 1)
        precondition(!launch.clientPrompt && launch.serviceHelp(blocked: false).note != nil && launch.claimRecent(blocked: false))
        launch.stop()
        await drainMainQueue()
        print("Steam Mac: managed client events, rapid exit, recovery, stale refresh and timer boundary passed")
    }

    private static func testStandalone(in fixtures: URL) throws {
        let fm = FileManager.default
        let folder = fixtures.appendingPathComponent("bare")
        let main = folder.appendingPathComponent("demo")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        var manifest = DepotManifest(depotID: 1, manifestGID: 11, creationTime: 0,
                                     totalUncompressedSize: 0, totalCompressedSize: 0)
        let source = DeckMacTrial.Source(entry: .standalone("DEMO"), depots: [1:11])
        func verify(_ item: DeckMacTrial.Source, _ called: inout Bool) throws -> DeckMacTrial.Verified {
            try item.verify(manifests: [manifest], in: folder) { url, libraries in
                called = true
                precondition(libraries.isEmpty && url.lastPathComponent == "demo")
                return .init(imageBytes: 4096, libraries: [])
            }
        }
        for (file, type, reason) in [
            ("intel", DeckMacBundle.Architecture.intel64, DeckMacTrial.Failure.intel64 as DeckMacTrial.Failure?),
            ("mobile", .unknown, .architecture), ("launcher-script", .script, .script),
            ("Test.app/Contents/MacOS/Test", .apple, nil)
        ] {
            let bytes = try Data(contentsOf: fixtures.appendingPathComponent(file))
            try bytes.write(to: main, options: .atomic)
            let chunk = DepotManifest.ChunkEntry(sha: Data(Insecure.SHA1.hash(data: bytes)),
                crc: 0, offset: 0, compressedSize: 0, uncompressedSize: UInt32(bytes.count))
            manifest.files = [.init(filename: "demo", size: UInt64(bytes.count), flags: 0, chunks: [chunk])]
            let observed = DeckMacBundle.installedArchitecture(in: folder)
            precondition(observed == (type == .unknown ? nil : type))
            var called = false
            do {
                let result = try verify(source, &called)
                precondition(reason == nil && called && result.hashes.count == 1)
                precondition(result.executable.hasSuffix("/bare/demo") && result.hashes[result.executable] != nil)
            } catch let error as DeckMacTrial.Failure {
                precondition(!called && reason == error)
            }
        }
        for name in ["../demo", "nested/demo", "demo.exe", ".hidden", "Other"] {
            var called = false
            do {
                _ = try verify(.init(entry: .standalone(name), depots: [1:11]), &called)
                preconditionFailure("invalid or undeclared startup item")
            } catch DeckMacTrial.Failure.unsupported {} catch DeckMacTrial.Failure.undeclared {}
            precondition(!called)
        }
        let other = folder.appendingPathComponent("helper")
        try fm.copyItem(at: main, to: other)
        precondition(DeckMacBundle.installedArchitecture(in: folder) == nil)
        let first = manifest.files[0]
        manifest.files.append(.init(filename: "DEMO", size: first.size, flags: 0, chunks: first.chunks))
        var called = false
        do {
            _ = try verify(source, &called)
            preconditionFailure("ambiguous standalone executable")
        } catch DeckMacTrial.Failure.undeclared {} catch SteamFileError.invalid {}
        precondition(!called)
        print("Steam Mac: standalone CPU, verified program, ambiguity and path confinement passed")
    }

    private static func testApplicationMenu(_ startup: DeckMacTrial.Startup) {
        let observation = DeckMacLaunchObservation.shared
        var menu = DeckMacTrial.Startup.Monitor()
        precondition(observation.issueOnReturn(6, monitor: menu) == nil)
        startup.begin(52, build: 199, issue: .steamInit)
        observation.start(startup, id: 52, build: 199)
        precondition(observation.issueOnReturn(6, monitor: menu) == nil)
        precondition(menu.failure(kind: 12, code: 2) == nil && !menu.menuFailed)
        DeckMacLaunchObservation.observe(1, result: 1)
        precondition(observation.issueOnReturn(6, monitor: menu) == .steamInit)
        DeckMacLaunchObservation.observe(1, result: 0)
        precondition(observation.issueOnReturn(6, monitor: menu) == nil)
        DeckMacLaunchObservation.observe(5, result: 0)
        precondition(observation.issueOnReturn(6, monitor: menu) == .steamClient)
        DeckMacLaunchObservation.observe(5, result: 1)
        precondition(menu.failure(kind: 12, code: 1) == nil && menu.menuFailed)
        for status: Int32 in [0, 1, 5, 7, 8, 9, 11, 12] {
            precondition(observation.issueOnReturn(status, monitor: menu) == nil)
        }
        precondition(observation.issueOnReturn(6, monitor: menu) == .applicationMenu)
        precondition(menu.failure(kind: 12, code: 0) == nil && !menu.menuFailed)
        precondition(observation.issueOnReturn(6, monitor: menu) == nil)
        precondition(menu.failure(kind: 12, code: 1) == nil)
        var monitor = DeckMacTrial.Startup.Monitor()
        precondition(monitor.failure(kind: 9, code: -1) == .managedEntry)
        precondition(monitor.failure(kind: 12, code: 1) == nil)
        precondition(observation.issueOnReturn(6, monitor: monitor) == .managedEntry)
        for hint: DeckMacTrial.Startup.Issue in [.managedEntry, .steamInit, .steamClient] {
            precondition(!hint.returnNote.isEmpty && hint.returnNote != hint.note)
            precondition(!hint.returnNote.contains(deckText("上次", "last time")))
        }
        observation.opened()
        precondition(observation.issueOnReturn(6, monitor: menu) == nil)
        observation.stop()
        precondition(observation.issueOnReturn(6, monitor: menu) == nil)
        startup.begin(52, build: 200)
        observation.start(startup, id: 52, build: 200)
        guard let failure = observation.issueOnReturn(6, monitor: menu) else { preconditionFailure() }
        observation.record(failure)
        DeckMacLaunchObservation.observe(1, result: 1)
        DeckMacLaunchObservation.observe(1, result: 0)
        precondition(failure.returnNote == failure.note)
        observation.stop()
        precondition(startup.lastIssue(52, build: 200) == .applicationMenu)
        precondition(startup.lastIssue(52, build: 199) == nil)
        precondition(failure.note.contains(deckText("启动界面", "startup interface")) && !failure.note.contains("Steam"))
        startup.finish(52)
        print("Steam Mac: launch interface failure, recovery, service evidence and scoped returns passed")
    }

    private static func testEarlyExit(_ startup: DeckMacTrial.Startup) {
        let launch = DeckMacLaunchObservation.shared
        let now = ProcessInfo.processInfo.systemUptime
        let later = now + DeckMacLaunchObservation.recentDelay
        func begin(age: TimeInterval = 0, usb: Bool = false) {
            startup.begin(64, build: 110)
            launch.start(startup, id: 64, build: 110)
            if usb { DeckMacLaunchObservation.observe(6, result: 1) }
            launch.opened(at: now - age)
        }
        func last() -> DeckMacTrial.Startup.Issue? { startup.lastIssue(64, build: 110) }
        func exit(_ code: Int32) { DeckMacLaunchObservation.observe(3, result: code) }

        startup.begin(64, build: 110)
        launch.start(startup, id: 64, build: 110)
        exit(1)
        launch.opened(at: now - 20)
        DeckMacLaunchObservation.observe(4, result: 1)
        precondition(last() == .interrupted && !launch.claimRecent(blocked: false, at: later))
        var failedMenu = DeckMacTrial.Startup.Monitor()
        _ = failedMenu.failure(kind: 12, code: 1)
        precondition(launch.issueOnReturn(6, monitor: failedMenu) == .applicationMenu)
        launch.record(.applicationMenu, onReturn: true)
        precondition(last() == .applicationMenu)
        launch.stop()
        begin(age: 20)
        exit(2)
        DeckMacLaunchObservation.observe(5, result: 0)
        precondition(last() == nil && !launch.clientPrompt && !launch.claimRecent(blocked: false, at: later))
        launch.stop()

        begin()
        precondition(last() == nil && launch.issueOnReturn(6, monitor: .init()) == nil)
        exit(0)
        precondition(last() == nil && launch.issueOnReturn(0, monitor: .init()) == nil)
        launch.stop()
        begin()
        exit(1)
        guard let issue = last() else { preconditionFailure("lost early exit after first window") }
        precondition(issue == .earlyExit && launch.issueOnReturn(6, monitor: .init()) == issue)
        precondition(issue.note.contains(deckText("首个窗口", "first window")) && !issue.note.contains("Steam"))
        precondition(issue.returnNote != issue.note && !issue.returnNote.isEmpty)
        precondition(launch.issueOnReturn(0, monitor: .init()) == nil)
        precondition(!launch.claimRecent(blocked: false, at: later))
        DeckMacLaunchObservation.observe(4, result: 1)
        precondition(!launch.claimRecent(blocked: false, at: later))
        launch.stop()
        begin()
        precondition(last() == nil && launch.claimRecent(blocked: false, at: later))
        exit(2)
        precondition(last() == nil)
        launch.stop()

        // A press can be the game's own Exit button. If the guest returns
        // before delivery of the queued refresh, it must not claim play.
        begin()
        DeckMacLaunchObservation.observe(4, result: 1)
        exit(-1)
        precondition(!launch.claimRecent(blocked: false, at: later) && last() == nil)
        launch.stop()
        begin(age: DeckMacLaunchObservation.recentDelay)
        exit(2)
        precondition(last() == nil && !launch.claimRecent(blocked: false, at: later))
        launch.stop()
        begin(usb: true)
        exit(1)
        precondition(last() == nil && !launch.claimRecent(blocked: false, at: later))
        launch.stop()

        for name in ["-[NSWindow resize:]", "+[NSView make]"] {
            precondition(DeckMacTrial.Startup.interfaceName(for: 11, candidate: name) == name)
            precondition(DeckMacTrial.Startup.interfaceName(for: 6, candidate: name) == nil)
        }
        precondition(DeckMacTrial.Startup.interfaceName(for: 8, candidate: "NSView") == "NSView")
        precondition(DeckMacTrial.Startup.interfaceName(for: 11, candidate: "NSView") == nil)
        precondition(DeckMacTrial.Startup.interfaceName(for: 11, candidate: nil) == nil)
        begin()
        launch.record(.interface)
        precondition(last() == .interface && !launch.claimRecent(blocked: false, at: later))
        launch.stop()
        for beforeWindow in [true, false] {
            startup.begin(64, build: 110)
            launch.start(startup, id: 64, build: 110)
            if !beforeWindow { launch.opened() }
            DeckMacLaunchObservation.observe(5, result: 0)
            if beforeWindow { launch.opened() }
            precondition(last() == .steamClient)
            launch.record(.interface)
            DeckMacLaunchObservation.observe(5, result: 1)
            DeckMacLaunchObservation.observe(7, result: -27)
            precondition(last() == .interface && !launch.claimRecent(blocked: false, at: later))
            launch.stop()
        }
        begin(age: 120)
        launch.record(.interface)
        precondition(last() == nil)
        launch.stop()
        begin()
        launch.record(.managedEntry)
        launch.record(.interface)
        exit(2)
        precondition(last() == .managedEntry)
        launch.stop()
        begin()
        startup.begin(64, build: 111, issue: .unity)
        launch.record(.interface)
        exit(2)
        precondition(last() == nil && startup.lastIssue(64, build: 111) == .unity)
        launch.stop()
        startup.finish(64)
        print("Steam Mac: early exit, delayed refresh, explicit interface failure and marker ownership passed")
    }

    private static func testManagedRetry(_ startup: DeckMacTrial.Startup) {
        let launch = DeckMacLaunchObservation.shared
        let later = ProcessInfo.processInfo.systemUptime + DeckMacLaunchObservation.recentDelay + 1
        func begin() {
            startup.begin(65, build: 112, issue: .unity)
            launch.start(startup, id: 65, build: 112)
        }
        func last() -> DeckMacTrial.Startup.Issue? { startup.lastIssue(65, build: 112) }
        for clientFirst in [true, false] {
            begin()
            if clientFirst { DeckMacLaunchObservation.observe(5, result: 0) }
            launch.record(.codeSpace)
            if !clientFirst { DeckMacLaunchObservation.observe(5, result: 0) }
            launch.opened()
            precondition(last() == .steamClient && !launch.claimRecent(blocked: false, at: later))
            DeckMacLaunchObservation.observe(5, result: 1)
            precondition(last() == nil && launch.claimRecent(blocked: false, at: later))
            launch.stop()
        }
        for failure: DeckMacTrial.Startup.Issue in [.coreCLR, .coreCodeSpace] {
            for visible in [true, false] {
                begin()
                if visible { launch.opened() }
                launch.record(failure)
                if !visible { launch.opened() }
                precondition(last() == failure && !launch.claimRecent(blocked: false, at: later))
                launch.managedRuntimeReady()
                precondition(last() == nil && launch.claimRecent(blocked: false, at: later))
                launch.stop()
            }
            begin()
            launch.record(failure)
            precondition(launch.issueOnReturn(6, monitor: .init()) == failure)
            launch.opened()
            DeckMacLaunchObservation.observe(3, result: 1)
            launch.managedRuntimeReady()
            precondition(last() == failure && launch.issueOnReturn(6, monitor: .init()) == failure)
            precondition(!failure.returnNote.contains(deckText("上次", "last time")))
            launch.stop()
        }
        begin()
        launch.record(.coreCLR)
        DeckMacLaunchObservation.observe(5, result: 0)
        launch.managedRuntimeReady()
        precondition(last() == .steamClient)
        DeckMacLaunchObservation.observe(5, result: 1)
        precondition(last() == .unity)
        launch.opened()
        launch.record(.coreCLR)
        launch.record(.managedEntry)
        DeckMacLaunchObservation.observe(7, result: -27)
        launch.managedRuntimeReady()
        precondition(last() == .managedEntry && launch.pendingRuntimeIssue == nil)
        launch.stop()
        startup.finish(65)
        print("Steam Mac: failed CoreCLR startup, successful retry and independent failures passed")
    }

    private static func testShippingBundle(in directory: URL) throws {
        let prefix = "New.app/Contents/", entry = "Client"
        let source = DeckMacTrial.Source(entry: .application("New.app"), depots: [1: 11])
        let binary = try Data(contentsOf: directory.appendingPathComponent("Test.app/Contents/MacOS/Test"))
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": entry],
                                                       format: .binary, options: 0)
        var manifest = DepotManifest(depotID: 1, manifestGID: 11, creationTime: 0,
                                     totalUncompressedSize: 0, totalCompressedSize: 0)
        func add(_ name: String, _ bytes: Data) throws {
            let path = prefix + name, url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try bytes.write(to: url, options: .withoutOverwriting)
            let chunk = DepotManifest.ChunkEntry(sha: Data(Insecure.SHA1.hash(data: bytes)), crc: 0,
                offset: 0, compressedSize: 0, uncompressedSize: UInt32(bytes.count))
            manifest.files.append(.init(filename: path, size: UInt64(bytes.count), flags: 0, chunks: [chunk]))
        }
        func verify() throws -> DeckMacTrial.Verified {
            try source.verify(manifests: [manifest], in: directory) { _, extra in
                precondition(extra.isEmpty)
                return .init(imageBytes: 1024 * 1024, libraries: [])
            }
        }
        try add("Info.plist", info)
        try add("MacOS/" + entry, binary)
        try add("UE/Engine/Binaries/ThirdParty/Audio/Mac/libAudio.dylib", Data([1]))
        try add("UE/New/Content/Paks/base.pak", Data([2]))
        let selected = try verify()
        precondition(selected.engine == .unreal && selected.hashes.count == 2 && selected.managed.isEmpty)
        // Neither a file left on disk nor a changed executable can opt in.
        let pack = manifest.files.removeLast()
        let partial = try verify()
        precondition(partial.engine == .generic && partial.hashes == selected.hashes)
        manifest.files.append(pack)
        var changed = binary
        changed[changed.count - 1] ^= 1
        try changed.write(to: directory.appendingPathComponent(prefix + "MacOS/" + entry))
        do {
            _ = try verify()
            preconditionFailure("modified shipping executable")
        } catch DeckMacTrial.Failure.integrity {}
    }

    /// The iOS container may be /var/... to Foundation but /private/var/...
    /// to GuestLink. Use the same physical names as its realpath() calls.
    static func testTrial(in directory: URL) throws {
        var monitor = DeckMacTrial.Startup.Monitor()
        precondition(monitor.failure(kind: 0, code: -1) == nil)
        precondition(monitor.failure(kind: 1, code: 0) == nil)
        precondition(monitor.failure(kind: 2, code: EPERM) == .codeSpace)
        precondition(monitor.failure(kind: 6, code: ENOMEM) == nil)
        precondition(monitor.failure(kind: 1, code: -1) == .coreCLR)
        precondition(monitor.failure(kind: 6, code: EPERM) == nil)
        precondition(monitor.failure(kind: 1, code: -2147024888) == .coreCodeSpace)
        precondition(monitor.failure(kind: 3, code: 12) == nil)
        precondition(monitor.failure(kind: 9, code: 3) == nil)
        precondition(monitor.failure(kind: 9, code: -1) == .managedEntry && monitor.persistent == .managedEntry)

        let startup = DeckMacTrial.Startup(directory: directory)
        testApplicationMenu(startup)
        testEarlyExit(startup)
        testManagedRetry(startup)
        startup.begin(55, build: 123)
        precondition(startup.lastIssue(55, build: 123) == .interrupted)
        precondition(startup.lastIssue(55, build: 124) == nil)
        startup.begin(56, build: 123, issue: .coreCLR)
        precondition(startup.lastIssue(56, build: 123) == .coreCLR && startup.lastIssue(55, build: 123) == .interrupted)
        startup.begin(.max, build: .max, issue: .codeSpace)
        precondition(startup.lastIssue(Int(UInt32.max), build: .max) == .codeSpace)
        startup.finish(55)
        precondition(startup.lastIssue(55, build: 123) == nil && startup.lastIssue(-1, build: 123) == nil)
        precondition(startup.lastIssue(56, build: 123) == .coreCLR)
        startup.begin(56, build: 125, issue: .unity)
        precondition(startup.lastIssue(56, build: 123) == nil && startup.lastIssue(56, build: 125) == .unity)
        startup.finish(56)
        startup.begin(.max, build: .max, issue: .steamInit)
        precondition(startup.lastIssue(Int(UInt32.max), build: .max) == .steamInit)
        startup.finish(.max)

        // A background request can fail before any UI event arrives. A
        // later successful initialization may recover, and a game that
        // actually displays a window must not retain a speculative hint.
        let launch = DeckMacLaunchObservation.shared
        startup.begin(57, build: 221)
        launch.start(startup, id: 57, build: 221)
        DispatchQueue.global().sync { DeckMacLaunchObservation.observe(1, result: 2) }
        precondition(startup.lastIssue(57, build: 221) == .steamClient)
        DeckMacLaunchObservation.observe(1, result: 0)
        precondition(startup.lastIssue(57, build: 221) == .interrupted)
        DeckMacLaunchObservation.observe(1, result: 1)
        precondition(startup.lastIssue(57, build: 221) == .steamInit)
        DeckMacLaunchObservation.observe(2, result: 1)
        precondition(startup.lastIssue(57, build: 221) == .desktopGL)
        startup.begin(57, build: 221, issue: .codeSpace)
        DeckMacLaunchObservation.observe(1, result: 2)
        precondition(startup.lastIssue(57, build: 221) == .codeSpace)
        startup.begin(57, build: 222)
        DeckMacLaunchObservation.observe(1, result: 2)
        precondition(startup.lastIssue(57, build: 222) == .interrupted)
        precondition(launch.serviceHelp(blocked: false).note == nil)
        launch.opened()
        DeckMacLaunchObservation.observe(3, result: 1)
        precondition(startup.lastIssue(57, build: 222) == .interrupted)
        launch.stop()
        startup.finish(57)
        launch.start(startup, id: 57, build: 222)
        launch.opened()
        DeckMacLaunchObservation.observe(1, result: 1)
        precondition(launch.serviceHelp(blocked: false).note?.contains(deckText("初始化失败", "failed to initialize")) == true)
        precondition(startup.lastIssue(57, build: 222) == nil)
        DeckMacLaunchObservation.observe(1, result: 0)
        precondition(launch.serviceHelp(blocked: false).note == nil)
        launch.stop()
        DeckMacLaunchObservation.observe(1, result: 2)
        precondition(launch.serviceHelp(blocked: false).note == nil)
        precondition(startup.lastIssue(57, build: 222) == nil)

        // The same failed API is optional for some games. Only a nonzero
        // guest exit during startup can restore a marker after first display.
        startup.begin(58, build: 223)
        launch.start(startup, id: 58, build: 223)
        launch.opened()
        DeckMacLaunchObservation.observe(1, result: 1)
        DeckMacLaunchObservation.observe(3, result: 0)
        precondition(startup.lastIssue(58, build: 223) == nil)
        launch.stop()
        launch.start(startup, id: 58, build: 223)
        launch.opened()
        DeckMacLaunchObservation.observe(1, result: 1)
        DeckMacLaunchObservation.observe(1, result: 0)
        DeckMacLaunchObservation.observe(3, result: 2)
        precondition(startup.lastIssue(58, build: 223) == .earlyExit)
        launch.stop()
        startup.begin(58, build: 223)
        launch.start(startup, id: 58, build: 223)
        launch.opened()
        DeckMacLaunchObservation.observe(1, result: 1)
        DispatchQueue.global().sync { DeckMacLaunchObservation.observe(3, result: 2) }
        launch.opened()
        launch.stop()
        precondition(startup.lastIssue(58, build: 223) == .steamInit)
        precondition(startup.lastIssue(58, build: 224) == nil)
        startup.begin(58, build: 224)
        launch.start(startup, id: 58, build: 224)
        launch.opened(at: ProcessInfo.processInfo.systemUptime - 120)
        DeckMacLaunchObservation.observe(1, result: 2)
        DeckMacLaunchObservation.observe(3, result: 1)
        precondition(startup.lastIssue(58, build: 224) == nil)
        launch.stop()
        startup.begin(58, build: 225, issue: .managedEntry)
        launch.start(startup, id: 58, build: 225)
        launch.opened(keepingIssue: true)
        DeckMacLaunchObservation.observe(1, result: 2)
        DeckMacLaunchObservation.observe(3, result: -1)
        precondition(startup.lastIssue(58, build: 225) == .managedEntry)
        launch.stop()
        startup.finish(58)
        DeckMacLaunchObservation.observe(3, result: 2)
        precondition(startup.lastIssue(58, build: 225) == nil)
        // A transient window, a stalled service, and an explicit client
        // failure dialog must not promote an unsuccessful attempt to Recent.
        launch.start(startup, id: 59, build: 226)
        DeckMacLaunchObservation.observe(4, result: 1)
        launch.opened(at: 10)
        precondition(!launch.claimRecent(blocked: false, at: 11))
        DeckMacLaunchObservation.observe(1, result: 1)
        precondition(!launch.claimRecent(blocked: false, at: 110))
        DeckMacLaunchObservation.observe(4, result: 1)
        precondition(!launch.claimRecent(blocked: true, at: 110))
        precondition(launch.claimRecent(blocked: false, at: 111))
        precondition(!launch.claimRecent(blocked: false, at: 113))
        launch.stop()
        precondition(!launch.claimRecent(blocked: false, at: 120))
        launch.start(startup, id: 59, build: 227)
        launch.opened(at: 10)
        precondition(!launch.claimRecent(blocked: false, at: 10))
        precondition(launch.claimRecent(blocked: false, at: 10 + DeckMacLaunchObservation.recentDelay))
        launch.stop()
        launch.start(startup, id: 870780, build: 21225456)
        launch.controllerPressed()
        launch.opened(at: 10)
        precondition(!launch.claimRecent(blocked: false, at: 25))
        precondition(!launch.claimRecent(blocked: false, at: 180))
        launch.controllerPressed()
        precondition(launch.claimRecent(blocked: false, at: 181))
        DeckMacLaunchObservation.observe(4, result: 1)
        precondition(!launch.claimRecent(blocked: false, at: 182))
        launch.stop()
        // A successful runtime retry must not turn Control's splash into
        // play. A late controller event after exit must also be ignored.
        launch.start(startup, id: 870780, build: 21225456)
        launch.record(.coreCLR)
        launch.opened(at: 10)
        DeckMacLaunchObservation.observe(1, result: 0)
        launch.managedRuntimeReady()
        precondition(!launch.claimRecent(blocked: false, at: 180))
        DeckMacLaunchObservation.observe(3, result: 1)
        launch.controllerPressed()
        precondition(!launch.claimRecent(blocked: false, at: 181))
        launch.stop()
        launch.start(startup, id: 870781, build: 21225456)
        launch.opened(at: 10)
        precondition(launch.claimRecent(blocked: false, at: 25))
        launch.stop()
        launch.start(startup, id: 870780, build: 21225457)
        launch.opened(at: 10)
        precondition(launch.claimRecent(blocked: false, at: 25))
        launch.stop()
        launch.start(startup, id: 59, build: 228)
        launch.opened()
        DeckMacLaunchObservation.observe(1, result: 1)
        DeckMacLaunchObservation.observe(4, result: 1)
        precondition(launch.claimRecent(blocked: false))
        DeckMacLaunchObservation.observe(3, result: 1)
        precondition(startup.lastIssue(59, build: 228) == nil)
        launch.stop()

        precondition(DeckMacBundle.installedArchitecture(in: directory) == .apple)
        for name in ["intel", "legacy-intel"] {
            let intel = directory.appendingPathComponent(name)
            precondition(DeckMacBundle.architecture(of: intel) == .intel64)
            precondition(!DeckMacBundle.isArmMacExecutable(intel))
        }
        precondition(DeckMacBundle.architecture(of: directory.appendingPathComponent("mobile")) == .unknown)
        precondition(DeckMacBundle.architecture(of: directory.appendingPathComponent("launcher-script")) == .script)
        let sample = directory.appendingPathComponent("IntelGame")
        let contents = sample.appendingPathComponent("Game.app/Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: directory.appendingPathComponent("Test.app/Contents/Info.plist"),
                                         to: contents.appendingPathComponent("Info.plist"))
        try FileManager.default.copyItem(at: directory.appendingPathComponent("intel"),
                                         to: contents.appendingPathComponent("MacOS/Test"))
        precondition(DeckMacBundle.installedArchitecture(in: sample) == .intel64)
        try FileManager.default.createDirectory(at: sample.appendingPathComponent("Helper.app"), withIntermediateDirectories: true)
        precondition(DeckMacBundle.installedArchitecture(in: sample) == nil)

        try testStandalone(in: directory)

        let prefix = "Test.app/Contents/"
        let mono = prefix + "Frameworks/libmonobdwgc-2.0.dylib"
        let unity = prefix + "Frameworks/UnityPlayer.dylib"
        let arm = prefix + "Resources/data_Game_macos_arm64/"
        let x64 = prefix + "Resources/data_Game_macos_x86_64/"
        func runtime(_ candidates: [String]) -> Set<String> {
            Set(DeckMacTrial.Source.runtimeFiles(in: candidates, prefix: prefix))
        }
        precondition(runtime([mono]).isEmpty)
        let yoyo = prefix + "Frameworks/libYoYoGamepad.dylib"
        precondition(runtime([yoyo, "Other.app/Contents/Frameworks/libYoYoGamepad.dylib"]) == [yoyo])
        precondition(runtime([unity, mono, mono, yoyo, prefix + "Frameworks/unlisted.dylib",
                              "Other.app/Contents/Frameworks/GameAssembly.dylib"]) == [mono, yoyo])
        precondition(DeckMacTrial.Source.optionalModule("Frameworks/libYoYoGamepad.dylib"))
        precondition(!DeckMacTrial.Source.optionalModule("Frameworks/other.dylib"))
        precondition(runtime([unity, mono, mono, prefix + "Frameworks/unlisted.dylib",
                              "Other.app/Contents/Frameworks/GameAssembly.dylib"]) == [mono])
        let plugins = ["PlugIns/Sample.bundle/Contents/MacOS/Sample", "PlugIns/Physics.bundle",
                       "PlugIns/libDrawing.dylib", "PlugIns/Example.bundle/Contents/MacOS/libExample.dylib"]
        let extra = ["Resources/Another.bundle", "Other.app/Contents/PlugIns/Test.bundle",
                     "PlugIns/Example.bundle/Contents/MacOS/Helper", "PlugIns/.hidden.bundle",
                     "PlugIns/Example.bundle/Resources/MacOS/Example", "PlugIns/More/libNested.dylib"]
        let paths = (plugins + extra).map { prefix + $0 }
        precondition(runtime(paths).isEmpty)
        precondition(runtime([unity] + paths) == Set(plugins.map { prefix + $0 }))
        precondition(DeckMacBundle.isArmMacLibrary(directory.appendingPathComponent(prefix + "Frameworks/library.dylib")))
        precondition(!DeckMacBundle.isArmMacLibrary(directory.appendingPathComponent(prefix + "MacOS/Test")))
        precondition(!DeckMacBundle.isArmMacLibrary(directory.appendingPathComponent("intel")))
        let dataFolder = prefix + "Resources/Data/Managed/"
        let scripts = ["mscorlib.dll", "UnityEngine.CoreModule.dll", "Game.dll"].map { dataFolder + $0 }
        let full = [unity, mono] + scripts + [dataFolder + "Other/Ignore.dll", "Other.app/Contents/Game.dll"]
        let pluginsOnly = Array(runtime(full))
        precondition(pluginsOnly == [mono])
        let graph = [unity] + pluginsOnly
        precondition(DeckMacTrial.Source.unityAssemblies(in: full, libraries: graph, prefix: prefix) == scripts.sorted())
        for unsupported in [pluginsOnly, [unity], graph + [prefix + "Frameworks/GameAssembly.dylib"]] {
            precondition(DeckMacTrial.Source.unityAssemblies(in: full, libraries: unsupported, prefix: prefix).isEmpty)
        }
        precondition(DeckMacTrial.Source.unityAssemblies(in: full + [dataFolder + "GAME.dll"], libraries: graph,
                                                       prefix: prefix).isEmpty)
        precondition(DeckMacTrial.Source.unityAssemblies(in: Array(scripts.dropFirst()), libraries: graph,
                                                       prefix: prefix).isEmpty)
        let sdk = ["Game.dll", "Game.runtimeconfig.json", "Game.deps.json", "System.Private.CoreLib.dll", "GodotSharp.dll"]
        let managedPaths = sdk.map { arm + $0 }
        func managed(_ paths: [String], runtimes: [String] = [arm + "libcoreclr.dylib"]) -> [String] {
            DeckMacTrial.Source.managedFiles(in: paths, libraries: runtimes, prefix: prefix)
        }
        precondition(managed(managedPaths + [arm + "plugins/Fake.dll", x64 + "Other.dll"]) == managedPaths.sorted())
        precondition(managed(managedPaths, runtimes: [x64 + "libcoreclr.dylib"]).isEmpty)
        precondition(managed(managedPaths + [arm + "GAME.dll"]).isEmpty)
        precondition(managed(Array(managedPaths.dropLast())).isEmpty)
        precondition(managed(managedPaths + [arm + "Extra.runtimeconfig.json"]).isEmpty)
        let config = #"{"runtimeOptions":{"tfm":"net9.0","includedFrameworks":[{"name":"Microsoft.NETCore.App","version":"9.0.7"}]}}"#
        precondition(DeckMacTrial.Source.supportsManaged(Data(config.utf8)))
        for bad in ["", "{}", config.replacingOccurrences(of: "net9.0", with: "net15.0"),
                    config.replacingOccurrences(of: "9.0.7", with: "8.0.7")] {
            precondition(!DeckMacTrial.Source.supportsManaged(Data(bad.utf8)))
        }
        let required = ["libhostfxr.dylib", "libhostpolicy.dylib", "libcoreclr.dylib"]
        let managed = required.map { arm + $0 }
        precondition(runtime(managed + required.map { x64 + $0 }) == Set(managed))
        precondition(runtime(managed + [prefix + "Resources/data_Other_macos_arm64/libhostfxr.dylib"]).isEmpty)
        let plugin = "test.macos.template_release"
        let framework = prefix + "Frameworks/" + plugin + ".framework/" + plugin
        precondition(runtime([framework]).isEmpty)
        precondition(runtime(managed + [framework, framework + ".extra", framework + "/file",
                                        prefix + "Frameworks/wrong.framework/" + plugin]) == Set(managed + [framework]))

        let classes = ["NSIBObjectData", "NSCustomObject", "NSNibOutletConnector", "NSMenuItem"]
        let outlets = ["PlayerApplication", "PlayerAppDelegate", "delegate",
                       "m_FullscreenMenuItem", "m_HideMenuItem", "m_QuitMenuItem"]
        func archive(labels: [String], classNames: [String], type: String = "NSKeyedArchiver") throws -> Data {
            let records: [Any] = labels + classNames.map { ["$classname": $0] as Any }
            return try PropertyListSerialization.data(fromPropertyList: [
                "$archiver": type, "$top": ["IB.objectdata": 1], "$objects": records
            ] as [String: Any], format: .binary, options: 0)
        }
        let menu = try archive(labels: outlets, classNames: classes)
        let wrongType = try archive(labels: outlets, classNames: classes, type: "Unrecognized")
        let missingDelegate = try archive(labels: Array(outlets.dropFirst(2)), classNames: classes)
        let noConnections = try archive(labels: outlets, classNames: ["NSIBObjectData"])
        precondition(DeckMacTrial.Source.isPlayerMenu(menu))
        for invalid in [Data(), Data("bplist00".utf8), wrongType, missingDelegate, noConnections,
                        menu + Data(repeating: 0, count: 1 << 20)] {
            precondition(!DeckMacTrial.Source.isPlayerMenu(invalid))
        }

        let names = ["Info.plist", "MacOS/Test", "Frameworks/library.dylib"].map { prefix + $0 }
        func physical(_ name: String) -> String {
            let value = realpath(directory.appendingPathComponent(name).path, nil)!
            defer { free(value) }
            return String(cString: value)
        }
        var manifest = DepotManifest(depotID: 1, manifestGID: 11, creationTime: 0,
                                     totalUncompressedSize: 0, totalCompressedSize: 0)
        for name in names {
            let bytes = try Data(contentsOf: directory.appendingPathComponent(name))
            let chunk = DepotManifest.ChunkEntry(sha: Data(Insecure.SHA1.hash(data: bytes)), crc: 0,
                offset: 0, compressedSize: 0, uncompressedSize: UInt32(bytes.count))
            manifest.files.append(.init(filename: name, size: UInt64(bytes.count), flags: 0, chunks: [chunk]))
        }
        let source = DeckMacTrial.Source(entry: .application("test.app"), depots: [1:11])
        let library = physical(names[2])
        func check(_ list: DepotManifest, _ libraries: [String]) throws -> DeckMacTrial.Verified {
            try source.verify(manifests: [list], in: directory) { _, _ in
                .init(imageBytes: 1024 * 1024, libraries: libraries)
            }
        }
        let result = try check(manifest, [library])
        precondition(Set(result.hashes.keys) == Set(names.map(physical)))
        precondition(result.executable == physical(names[1]))
        precondition(result.supplemental.isEmpty && !result.usesPlayerMenu && result.engine == .generic)

        // An Intel-only libYoYoGamepad.dylib must be skipped gracefully rather than breaking verify.
        let intelYoyo = directory.appendingPathComponent(yoyo)
        try FileManager.default.createDirectory(at: intelYoyo.deletingLastPathComponent(), withIntermediateDirectories: true)
        let intelBytes = try Data(contentsOf: directory.appendingPathComponent("intel"))
        try intelBytes.write(to: intelYoyo, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: intelYoyo) }
        var intelManifest = manifest
        let intelChunk = DepotManifest.ChunkEntry(sha: Data(Insecure.SHA1.hash(data: intelBytes)), crc: 0,
            offset: 0, compressedSize: 0, uncompressedSize: UInt32(intelBytes.count))
        intelManifest.files.append(.init(filename: yoyo, size: UInt64(intelBytes.count), flags: 0, chunks: [intelChunk]))
        let skipped = try check(intelManifest, [library])
        precondition(skipped.supplemental.isEmpty && skipped.hashes[physical(yoyo)] == nil)

        // Only bytes read while verifying the Steam chunk may select
        // this layout. A menu never becomes a loadable library.
        let nib = prefix + "Resources/MainMenu.nib/keyedobjects.nib"
        var managedGame = manifest
        var temporary: [URL] = []
        defer { for file in temporary { try? FileManager.default.removeItem(at: file) } }
        for path in [unity, mono, nib] {
            let file = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = path == nib ? menu : Data(path.utf8)
            try bytes.write(to: file, options: .withoutOverwriting)
            temporary.append(file)
            let chunk = DepotManifest.ChunkEntry(sha: Data(Insecure.SHA1.hash(data: bytes)), crc: 0,
                offset: 0, compressedSize: 0, uncompressedSize: UInt32(bytes.count))
            managedGame.files.append(.init(filename: path, size: UInt64(bytes.count), flags: 0, chunks: [chunk]))
        }
        let player = try check(managedGame, [physical(unity), physical(mono)])
        precondition(player.supplemental == [physical(mono)] && player.usesPlayerMenu && player.engine == .unity)
        precondition(player.hashes.count == 4 && player.hashes[physical(nib)] == nil)
        do {
            _ = try check(managedGame, [physical(unity)])
            preconditionFailure("missing supplemental runtime")
        } catch DeckMacTrial.Failure.dependencies {}
        try Data(repeating: 42, count: menu.count).write(to: directory.appendingPathComponent(nib))
        do {
            _ = try check(managedGame, [physical(unity), physical(mono)])
            preconditionFailure("modified player archive")
        } catch DeckMacTrial.Failure.integrity {}
        for path in [physical("mobile"), library + ".other", library + "/../library.dylib"] {
            do {
                _ = try check(manifest, [path])
                preconditionFailure("image outside the declared app")
            } catch DeckMacTrial.Failure.path {} catch DeckMacTrial.Failure.undeclared {}
        }
        do {
            _ = try check(manifest, [library, library])
            preconditionFailure("duplicate image")
        } catch DeckMacTrial.Failure.path {}
        for index in names.indices {
            var bad = manifest
            let chunk = bad.files[index].chunks[0]
            bad.files[index].chunks[0] = .init(sha: Data(repeating: 0, count: 20), crc: 0,
                offset: 0, compressedSize: 0, uncompressedSize: chunk.uncompressedSize)
            do {
                _ = try check(bad, [library])
                preconditionFailure("changed game image")
            } catch DeckMacTrial.Failure.integrity {}
        }
        let flatNib = prefix + "Resources/MainMenu.nib"
        let flatURL = directory.appendingPathComponent(flatNib)
        try FileManager.default.removeItem(at: directory.appendingPathComponent(nib))
        try FileManager.default.removeItem(at: flatURL)
        try menu.write(to: flatURL, options: .withoutOverwriting)
        temporary.append(flatURL)
        let old = managedGame.files.removeLast()
        managedGame.files.append(.init(filename: flatNib, size: old.size, flags: 0, chunks: old.chunks))
        let flat = try check(managedGame, [physical(unity), physical(mono)])
        precondition(flat.usesPlayerMenu && flat.hashes == player.hashes)
        try testShippingBundle(in: directory)
        print("Steam Mac: loader paths, dependency bounds and authenticated chunks passed")
    }
}
