// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import Foundation
@testable import DeckCore

final class GameToolTests: XCTestCase {
    private let fm = FileManager.default
    private var drive: URL!
    private var game: URL!
    private var root: DeckFileRoot!
    override func setUpWithError() throws {
        drive = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        game = drive.appendingPathComponent("Game")
        try fm.createDirectory(at: game.appendingPathComponent("汉化 & 日本語"), withIntermediateDirectories: true)
        root = try .init(base: drive, relative: DeckFilePath("Game"), windows: "C:\\Game")
    }
    override func tearDownWithError() throws { try fm.removeItem(at: drive) }

    private func image(_ name: String, x86: Bool = false, dll: Bool = false) throws -> DeckFileItem {
        let path = try DeckFilePath("汉化 & 日本語/" + name)
        var bytes = Data(repeating: 0, count: 512)
        bytes[0] = 77; bytes[1] = 90; bytes[60] = 80
        bytes[80] = 80; bytes[81] = 69
        bytes[84] = x86 ? 0x4c : 0x64; bytes[85] = x86 ? 1 : 0x86
        bytes[86] = 1; bytes[100] = 0xf0; bytes[102] = 2; bytes[103] = dll ? 0x20 : 0
        bytes[104] = 0x0b; bytes[105] = x86 ? 1 : 2
        try bytes.write(to: game.appendingPathComponent(path.string), options: .atomic)
        return .init(path: path, stamp: try XCTUnwrap(root.stamp(path)))
    }

    func testX86AndX64WithWideArguments() throws {
        let file = try image("tool.ExE", x86: true)
        let args = #""含 空格" & other /dir="C:\Games 日本語""#
        let run = try DeckToolRun(gameID: "game", root: root, program: file, arguments: args)
        XCTAssertEqual(run.bits, 32)
        XCTAssertEqual(run.cwd, "C:\\Game\\汉化 & 日本語")
        XCTAssertEqual(run.payload.prefix(4), Data("IDT1".utf8))
        let body = String(data: run.payload.dropFirst(4), encoding: .utf16LittleEndian)
        XCTAssertEqual(body, run.exe + "\0" + run.cwd + "\0" + args + "\0")
        let other = try DeckToolRun(gameID: "game", root: root, program: image("other.exe"), directory: .game)
        XCTAssertEqual(other.bits,64)
        XCTAssertEqual(other.cwd,root.windows)
        XCTAssertThrowsError(try DeckToolRun(gameID:"game", root:root, program:file, arguments:"a\nb"))
        XCTAssertThrowsError(try DeckToolRun.check(root, image("dll.exe", dll: true)))
        XCTAssertThrowsError(try DeckToolRun.check(root, image("file.dll")))
        _ = try image(file.name)
        XCTAssertThrowsError(try run.revalidate())
    }

    func testSupervisorHandoffCleanupAndExitReporting() throws {
        let tool = try image("安装.exe")
        let run = try DeckToolRun(gameID:"game", root:root, program:tool)
        let mock = try root.localURL(tool.path)
        var stage: DeckToolStage? = try DeckToolStage(request:run, drive:drive, binary:mock)
        let folder = drive.appendingPathComponent(try XCTUnwrap(stage?.directory))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("request")), run.payload)
        XCTAssertThrowsError(try DeckToolStage(request:run, drive:drive, binary:mock))
        let status = folder.appendingPathComponent("status")
        XCTAssertFalse(stage!.requestClose())
        let clock = Date()
        for state: UInt8 in [1,2,5] {
            try (Data("IDT1".utf8) + [state,0,0,0,0xc2,0x0b,0,0]).write(to: status, options: .atomic)
            XCTAssertEqual(stage?.result()?.finished, state == 5)
            XCTAssertEqual(stage!.requestClose(), state == 1)
            if state == 1 {
                XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("close").path))
                XCTAssertFalse(stage!.requestClose())
            }
            XCTAssertFalse(stage!.shouldReturn(userProcesses: 0, now: clock))
        }
        XCTAssertTrue(stage!.summary(quit: false).contains("3010"))
        XCTAssertFalse(stage!.shouldReturn(userProcesses: 1, now: clock + 7))
        XCTAssertFalse(stage!.shouldReturn(userProcesses: 0, now: clock + 8))
        XCTAssertFalse(stage!.shouldReturn(userProcesses: 0, now: clock + 12))
        XCTAssertTrue(stage!.shouldReturn(userProcesses: 0, now: clock + 14))
        XCTAssertFalse(stage!.shouldReturn(userProcesses: 0, now: clock + 18))
        stage = nil
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(try root.stamp(tool.path),tool.stamp)
    }

    private func writeStatus(_ state: DeckToolResult.State, code: UInt8 = 0, to status: URL) throws {
        let data = Data("IDT1".utf8) + [UInt8(state.rawValue),0,0,0,code,0,0,0]
        try data.write(to: status, options: .atomic)
    }

    private func runningStage() throws -> (stage: DeckToolStage, status: URL, close: URL) {
        let tool = try image("tool.exe")
        let run = try DeckToolRun(gameID: "game", root: root, program: tool)
        let stage = try DeckToolStage(request: run, drive: drive, binary: root.localURL(tool.path))
        let folder = drive.appendingPathComponent(stage.directory)
        let status = folder.appendingPathComponent("status")
        try writeStatus(.running, to: status)
        return (stage, status, folder.appendingPathComponent("close"))
    }

    func testCloseLeavesStatusChangeForNextPoll() throws {
        for state: DeckToolResult.State in [.children, .exited, .failed, .untracked] {
            let (stage, status, close) = try runningStage()
            let running = try XCTUnwrap(stage.result())
            XCTAssertEqual(running.state, .running)
            try writeStatus(state, code: 5, to: status)
            XCTAssertFalse(stage.requestClose())
            XCTAssertFalse(fm.fileExists(atPath: close.path))
            XCTAssertEqual(stage.last, running, "Close consumed \(state) before the poll")
            let next = try XCTUnwrap(stage.result())
            XCTAssertEqual(next.state, state)
            XCTAssertEqual(next.code, 5)
            XCTAssertEqual(stage.last, next)
            XCTAssertEqual(stage.result(), next)
        }
    }

    func testCloseKeepsNewestStatusIfFileDisappearsBeforePoll() throws {
        for state: DeckToolResult.State in [.children, .exited, .failed, .untracked] {
            let (stage, status, close) = try runningStage()
            XCTAssertEqual(stage.result()?.state, .running)
            try writeStatus(state, code: 5, to: status)
            XCTAssertFalse(stage.requestClose())
            try fm.removeItem(at: status)
            XCTAssertFalse(stage.requestClose())
            XCTAssertFalse(fm.fileExists(atPath: close.path))
            XCTAssertEqual(stage.last?.state, .running)
            let next = try XCTUnwrap(stage.result())
            XCTAssertEqual(next.state, state)
            XCTAssertEqual(next.code, 5)
        }
    }

    func testCloseBeforeFirstPollKeepsClosePromptAndRunningFallback() throws {
        let (stage, status, close) = try runningStage()
        XCTAssertNil(stage.last)
        XCTAssertTrue(stage.requestClose())
        let running = try XCTUnwrap(stage.last)
        XCTAssertEqual(running.state, .running)
        XCTAssertEqual(stage.result(), running)
        XCTAssertFalse(stage.requestClose())
        try fm.removeItem(at: close)
        try fm.removeItem(at: status)
        XCTAssertTrue(stage.requestClose())
        XCTAssertEqual(stage.result(), running)
    }

    func testPollReadsExitIfChildrenFinishAfterCloseTap() throws {
        let (stage, status, _) = try runningStage()
        XCTAssertEqual(stage.result()?.state, .running)
        try writeStatus(.children, to: status)
        XCTAssertFalse(stage.requestClose())
        try writeStatus(.exited, to: status)
        XCTAssertEqual(stage.result()?.state, .exited)
    }

    func testBrokenProgramsAndGuestStatus() throws {
        let item = try image("short.exe")
        let url = try root.localURL(item.path)
        var data = try Data(contentsOf: url)
        for index in [0,60,80,85,86,102,104] {
            var corrupted = data
            corrupted[index] = index == 102 ? 0 : 255
            try corrupted.write(to: url)
            let bad = DeckFileItem(path:item.path, stamp:try XCTUnwrap(root.stamp(item.path)))
            XCTAssertThrowsError(try DeckToolRun.check(root, bad), "bad PE at \(index)")
        }
        data.removeLast(300)
        try data.write(to: url)
        XCTAssertThrowsError(try DeckToolRun.check(root, .init(path:item.path, stamp:try XCTUnwrap(root.stamp(item.path)))))
        XCTAssertNil(DeckToolResult(Data(repeating: 0, count: 12)))
        let status = DeckToolResult(Data("IDT1".utf8) + [4,0,0,0,193,0,0,0])
        XCTAssertTrue(status?.message.contains(DeckLanguage.isChinese ? "架构" : "architecture") == true)
    }

    func testTemporaryGraphicsAndManagedHeapLeaveOtherOptionsOut() throws {
        let key = "env.DOTNET_GCRegionRange"
        let general = ["gl-backend": "GLES", "env.MADEIRA_JAPANESE": "1", "pool": "256"]
        typealias Mode = DeckToolRun.Graphics
        XCTAssertEqual(Mode.inherit.settings(game: general),
                       "gl-backend = gles")
        XCTAssertEqual(Mode.zink.settings(game: general),
                       "gl-backend = zink")
        XCTAssertNil(Mode.inherit.settings(game: [:]))
        XCTAssertEqual(Mode.gles.settings(game: [key: "0x80000000"]),
                       "gl-backend = gles\n\(key) = 80000000")
        XCTAssertNil(Mode.inherit.settings(game: [key: "1\nother = 2", "gl-backend": "zink\nother = 2"]))
    }
}
