// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Combine

/// Hold security-scoped access only as long as a pending import needs it.
/// No external URL can select a destination, start a program or replace a file.
final class DeckPickedFile: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }

    func stage(in batch: DeckFileBatch, to target: DeckFilePath) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var failure: NSError?
        var result: Result<Void, Error>?
        coordinator.coordinate(readingItemAt: url, options: [.withoutChanges], error: &failure) { file in
            result = Result { try batch.add(file, to: target, name: url.lastPathComponent) }
        }
        guard let result, failure == nil else {
            throw DeckFileError.message(deckText("无法读取所选文件。请在「文件」中下载到本机，再重新选择。", "Can’t read the selected file. Download it to this device in Files, then select it again."))
        }
        try result.get()
    }
}

@MainActor final class DeckFileInbox: ObservableObject {
    static let shared = DeckFileInbox()
    @Published private(set) var items = [DeckPickedFile]()
    @Published var message: String?
    var open = false

    func receive(_ url: URL) {
        guard !items.contains(where: { $0.url == url }) else { return }
        guard url.isFileURL, items.count < 32, (try? DeckFilePath.component(url.lastPathComponent)) != nil,
              ["zip","7z","exe","xdelta","xdelta3","vcdiff","ttf","ttc","otf"].contains(url.pathExtension.lowercased()) else {
            message = deckText("请在游戏详情的「管理游戏文件」里直接选择要导入的文件。", "Open Manage Game Files on the game page and select the files to import there.")
            return
        }
        let file = DeckPickedFile(url)
        let inbox = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)
        guard file.scoped || url.deletingLastPathComponent().resolvingSymlinksInPath().path == inbox.resolvingSymlinksInPath().path else {
            message = deckText("系统未授予读取权限。请打开游戏详情，点「管理游戏文件 → 导入文件」。", "Access denied. Open the game page and choose Manage Game Files → Import Files.")
            return
        }
        items.append(file)
        if !open { message = deckText("收到 \(items.count) 个文件。请在游戏库选择已安装的 Windows 游戏，打开「管理游戏文件」，进入目标文件夹后点「导入分享文件」。",
                "Files received: \(items.count). Select an installed Windows game in your library, open Manage Game Files, go to the destination folder and tap Import Shared Files.") }
    }

    func remove(_ chosen: [DeckPickedFile]) {
        let ids = Set(chosen.map(\.id))
        items.removeAll { ids.contains($0.id) }
    }
}
