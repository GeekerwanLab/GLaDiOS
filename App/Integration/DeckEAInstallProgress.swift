// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// EAappInstaller exits before its background service downloads, verifies
/// and switches to the new client. Only probe after a successful bootstrap.
/// Read file metadata only, never the package, service logs or account data.
struct DeckEAInstallProgress {
    // A preallocated file can change without growing. A replacement can
    // also keep the old timestamp, so compare the file number as well.
    private struct FileStamp: Equatable {
        let bytes: Int64
        let modified: Date?
        let fileNumber: UInt64?

        init(_ attributes: [FileAttributeKey: Any]?) {
            bytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            modified = attributes?[.modificationDate] as? Date
            fileNumber = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        }
    }

    private struct Snapshot: Equatable {
        var folders = [String]()
        var payload = [FileStamp]()
        var packages = [FileStamp]()
        var packageBytes: Int64 = 0
        var complete: Bool {
            folders.count == 1 && payload.count == components.count &&
                payload.allSatisfy { $0.bytes > 0 } && packages.isEmpty
        }
    }
    private static let components = ["EASteamLauncher.exe", "EABackgroundService.exe",
                                     "EADesktop.exe", "libcef.dll"]
    private var observed: Snapshot?
    private var changed: Date?
    private var checked: Date?
    var isMonitoring: Bool { observed != nil }

    private static func snapshot(_ drive: URL) -> Snapshot {
        let fs = FileManager.default
        func metadata(_ url: URL, _ kind: FileAttributeType) -> [FileAttributeKey: Any]? {
            guard let a = try? fs.attributesOfItem(atPath: url.path),
                  a[.type] as? FileAttributeType == kind else { return nil }
            return a
        }
        var root = drive
        for name in ["Program Files", "Electronic Arts", "EA Desktop"] {
            root.appendPathComponent(name)
            guard metadata(root, .typeDirectory) != nil else { return Snapshot() }
        }
        guard let names = try? fs.contentsOfDirectory(atPath: root.path), names.count <= 64 else {
            return Snapshot()
        }
        var state = Snapshot()
        for name in names.sorted() {
            let item = root.appendingPathComponent(name)
            // The updater leaves its signed download beside the version
            // directories until the swap. Its name varies by client build.
            if let attributes = metadata(item, .typeRegular) {
                let file = FileStamp(attributes)
                if file.bytes >= 1 << 20 {
                    // Track every candidate but display only the largest.
                    state.packages.append(file)
                    state.packageBytes = max(state.packageBytes, file.bytes)
                }
                continue
            }
            guard metadata(item, .typeDirectory) != nil else { continue }
            let client: URL
            if name == "EA Desktop" {
                client = item
            } else {
                guard name.first?.isNumber == true, name.contains("."),
                      name.allSatisfy({ $0.isNumber || ".-".contains($0) }) else { continue }
                client = item.appendingPathComponent("EA Desktop")
                guard metadata(client, .typeDirectory) != nil else { continue }
            }
            let files = components.map { FileStamp(metadata(client.appendingPathComponent($0), .typeRegular)) }
            // An empty mount point may coexist with the version directory.
            if name == "EA Desktop", !files.contains(where: { $0.bytes > 0 }) { continue }
            state.folders.append(name)
            state.payload.append(contentsOf: files)
        }
        return state
    }

    /// The normal registry-flush countdown starts with a stable payload.
    /// A later download or directory change invalidates the offer. Never
    /// report success because an installer stayed quiet for a long time.
    mutating func pending(drive: URL, now: Date, finishedAt: inout Date?, confirming: Bool = false) -> String? {
        // Keep the HUD's one-second throttle. A tap can arrive just after a background write.
        if confirming || checked.map({ !(0..<1).contains(now.timeIntervalSince($0)) }) ?? true {
            let next = Self.snapshot(drive)
            if next != observed || (checked ?? now) > now {
                changed = now
                observed = next
            }
            checked = now
        }
        let age = now.timeIntervalSince(changed ?? now)
        if observed?.complete == true, age >= 8 {
            finishedAt = changed
            return nil
        }
        finishedAt = nil
        if age >= 180 {
            return deckText("EA app 安装状态已超过 3 分钟没有变化。请打开 Windows 桌面查看是否有提示。若安装中断，可在游戏详情的「首次安装」中选择下次重新运行。",
                    "EA app setup hasn’t changed in over 3 minutes. Check the Windows desktop for prompts. If setup stopped, open First-Time Setup on the game page and choose to run it again next time.")
        }
        if let bytes = observed?.packageBytes, bytes > 0 {
            return deckText("EA app 正在下载或处理更新，当前安装包约 \(bytes / 1_000_000) MB。请保持 GLaDiOS 打开。",
                    "The EA app is downloading or installing an update (about \(bytes / 1_000_000) MB). Keep GLaDiOS open.")
        }
        return deckText("EA app 正在准备启动器和后台服务。完成更新前请保持 GLaDiOS 打开。",
                "The EA app is preparing the launcher and background services. Keep GLaDiOS open until the update finishes.")
    }
}
#endif
