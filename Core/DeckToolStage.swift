// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// A single-use handoff within the active prefix. The stage is a sibling of
/// the games, so a repair, a downloaded archive or a game-owned directory
/// cannot replace the launcher. Never recursively remove a guest directory.
final class DeckToolStage {
    static let host = "GLaDiOSToolHost.exe"
    let directory: String
    let gameDirectory: String
    let program: DeckWindowsProgram
    private let parent: Int32
    private let folder: Int32
    private(set) var last: DeckToolResult?
    // A close request can observe a new status before the next poll publishes it.
    private var latest: DeckToolResult?
    private var emptySince: Date?
    private var closing = false
    var relative: String { directory + "/" + Self.host }

    init(request: DeckToolRun, drive: URL, binary: URL) throws {
        try request.revalidate()
        let bytes = try Data(contentsOf: binary)
        guard (256...512_000).contains(bytes.count), bytes.starts(with: [77,90]) else {
            throw DeckFileError.message(deckText("临时程序组件缺失。请重新安装完整版 GLaDiOS。", "The temporary program component is missing. Reinstall the full version of GLaDiOS."))
        }
        let name = "GLaDiOS-" + request.id.uuidString
        let base = Darwin.open(drive.path, DeckFileRoot.directoryFlags)
        guard base >= 0 else { throw DeckFileError.system }
        guard mkdirat(base, name, 0o700) == 0 else {
            let error = DeckFileError.system
            close(base)
            throw error
        }
        let dir = openat(base, name, DeckFileRoot.directoryFlags)
        guard dir >= 0 else { close(base); throw DeckFileError.storage }
        parent = base
        folder = dir
        directory = name
        gameDirectory = request.root.windows
        program = DeckWindowsProgram(root: request.root, file: request.program, arguments: request.arguments)
        try create(Self.host, bytes)
        try create("request", request.payload)
    }

    private func create(_ name: String, _ data: Data) throws {
        let fd = openat(folder, name, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DeckFileError.system }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
    }

    /// One close request per tap. When the main process has already exited,
    /// the existing Wine keyboard shortcut can still reach a child dialog.
    func requestClose() -> Bool {
        guard let status = readStatus(), status.state == .running else { return false }
        // Keep the close prompt visible even before the first running poll.
        // Leave all other state changes for pollTool to announce.
        last = status
        do { try create("close", Data()); return true }
        catch { return false }
    }

    deinit {
        for file in ["request", "status", "status.tmp", "close", Self.host] { unlinkat(folder, file, 0) }
        if let stamp = try? DeckFileStamp.read(folder),
           (try? DeckFileRoot.stamp(parent, directory)) == stamp {
            unlinkat(parent, directory, AT_REMOVEDIR)
        }
        close(folder)
        close(parent)
    }

    func result() -> DeckToolResult? {
        last = readStatus()
        return last
    }

    private func readStatus() -> DeckToolResult? {
        // The single-use host stops reporting after its terminal status.
        if let latest, latest.finished { return latest }
        let fd = openat(folder, "status", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return latest }
        defer { close(fd) }
        guard let stamp = try? DeckFileStamp.read(fd), stamp.size == 12 else { return latest }
        var bytes = [UInt8](repeating: 0, count: 12)
        if Darwin.read(fd, &bytes, 12) == 12, let result = DeckToolResult(Data(bytes)) {
            latest = result
        }
        return latest
    }

    /// Some Wine versions do not implement job accounting. In either case
    /// also wait for the bridge to report no live user process for a grace
    /// period. A new dialog or separate worker cancels the countdown.
    func shouldReturn(userProcesses: Int, now: Date = Date()) -> Bool {
        guard !closing, let last, last.finished, userProcesses == 0 else {
            emptySince = nil
            return false
        }
        guard let start = emptySince else { emptySince = now; return false }
        closing = now.timeIntervalSince(start) >= (last.state == .untracked ? 6 : 3)
        return closing
    }

    func summary(quit: Bool) -> String {
        let status = result()
        let requested = deckText("已要求结束临时程序。请检查安装是否完成。", "Requested termination of the temporary program. Check whether installation finished.")
        let prefix: String
        if let status, status.finished {
            prefix = status.message
        } else if let status, status.state == .children {
            prefix = (quit ? requested + "\n" : "") + status.message(sessionEnded: true)
        } else if quit {
            prefix = requested
        } else {
            prefix = deckText("临时程序未返回退出码。请检查安装文件、运行库和剩余空间。", "The temporary program didn’t return an exit code. Check installation files, runtimes and free space.")
        }
        return prefix + deckText("\n游戏入口已保留。请完全退出并重新打开 GLaDiOS，再启动游戏。", "\nYour game entry was kept. Close GLaDiOS in the app switcher and reopen it before playing.")
    }
}
