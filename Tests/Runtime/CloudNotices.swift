// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct LogStore {
    static let shared = Self()
    func log(_ message: String) {}
}

// check_partners.py supplies the real notice, actions, cloudClear and cloudWait.
@MainActor final class SteamOwnedLibrary {
    static let shared = SteamOwnedLibrary()
    var holds = [Int: CloudHold]()
    var cloudWaitingFor: Int?
    var pending: CheckedContinuation<Void, Never>?

    func cloudHold(_ id: Int) -> CloudHold? { holds[id] }
    func settleCloud(_ id: Int) async -> CloudHold? {
        precondition(cloudWaitingFor == nil)
        cloudWaitingFor = id
        await withCheckedContinuation { pending = $0 }
        cloudWaitingFor = nil
        return holds[id]
    }
}

@main @MainActor
enum CloudNotices {
    static func checkDuoClose() {
        let view = NoticeView(), menu = view.systemMenu
        var actions: [String] = []
        let play = BCDMenuItem(id: "anyway", title: "", symbol: "") { actions.append("play") }
        let ordinary = BCDMenuContent(title: "", items: [play])
        for keys in ["A", "AA", "AB", "ABA", "ABB", "BA", "BB"] {
            actions.removeAll()
            menu.show(BCDMenuContent(title: "", items: [play], cancel: { actions.append("cancel") }, cardID: UUID()))
            for key in keys {
                if !menu.isOpen { view.command(key == "A" ? "accept" : "back") }
                else if key == "A" { menu.pick(play) }
                else { menu.dismiss() }
            }
            menu.show(ordinary) // A prompt update can also race the host.
            precondition(!menu.isOpen && actions.isEmpty)
            menu.closed()?()
            precondition(actions == [keys.contains("B") ? "cancel" : "play"] && menu.closed() == nil)
        }
        menu.show(ordinary)
        menu.pick(play)
        menu.dismiss()
        precondition(menu.closed() == nil)
    }

    static func checkRetries() async {
        let view = NoticeView(), steam = SteamOwnedLibrary.shared
        let library = view.library
        var started = [String]()
        func play(_ id: Int, _ name: String) {
            if view.cloudClear(id, name: name, retry: { play(id, name) }) { started.append(name) }
        }
        func waitForSync(_ id: Int?) async {
            for _ in 0..<1000 {
                if steam.cloudWaitingFor == id { return }
                await Task.yield()
            }
            preconditionFailure("Cloud check did not reach the expected state")
        }
        func finish(_ id: Int, _ result: SteamOwnedLibrary.CloudHold?) async {
            await waitForSync(id)
            steam.holds[id] = result
            guard let pending = steam.pending else { preconditionFailure("No pending cloud check") }
            steam.pending = nil
            pending.resume()
            await waitForSync(nil)
        }
        func checkIdle() {
            precondition(library.cloudRetry == nil && library.cloudNotice == nil && library.cloudBypass == nil)
        }

        steam.holds = [1: .stale, 2: .stale]
        play(1, "A")
        play(2, "B") // Before the task publishes cloudWaitingFor.
        await waitForSync(1)
        play(2, "B")
        play(1, "Other profile")
        await finish(1, .conflict(1))
        let first = library.cloudNotice!
        precondition(first.appID == 1 && first.message.contains(deckText("《A》", "A's saves")))
        play(2, "B")
        library.answerCloud(first, .play)
        precondition(started == ["A"])
        checkIdle()

        play(2, "B")
        await waitForSync(2)
        play(1, "A") // A already has a known conflict.
        precondition(library.cloudNotice == nil)
        await finish(2, .unchecked(nil))
        let failed = library.cloudNotice!
        library.answerCloud(failed, .sync(view.cloudWait))
        play(1, "A")
        await finish(2, .unchecked(nil))
        library.answerCloud(failed, .cancel) // Late dismissal of the same text.
        let again = library.cloudNotice!
        precondition(again.appID == 2 && again.kind == .unchecked && started == ["A"])
        library.answerCloud(again, .sync(view.cloudWait))
        await finish(2, nil)
        precondition(started == ["A", "B"])
        checkIdle()

        play(1, "A")
        library.answerCloud(library.cloudNotice!, .cancel)
        checkIdle()
        play(1, "A")
        library.answerCloud(first, .play)
        library.answerCloud(library.cloudNotice!, .choose)
        precondition(library.showDetail == 11 && started == ["A", "B"])
        checkIdle()

        // A launch can stop at an earlier admission check on re-entry.
        precondition(!view.cloudClear(1, name: "A", retry: {}))
        library.answerCloud(library.cloudNotice!, .play)
        checkIdle()

        steam.holds[1] = .syncing
        play(1, "A")
        let syncing = library.cloudNotice!
        library.answerCloud(syncing, .sync(view.cloudWait))
        library.answerCloud(syncing, .play)
        play(2, "B") // Already clear, but A is waiting for a sync.
        await finish(1, .syncing)
        precondition(library.cloudNotice?.kind == .syncing && started == ["A", "B"])
        library.answerCloud(library.cloudNotice!, .cancel)
        play(2, "B")
        precondition(started == ["A", "B", "B"])
        checkIdle()
    }

    static func main() async {
        checkDuoClose()
        await checkRetries()
        precondition(exitDetail(0xc0000096).contains(deckText("0xC0000096（特权指令异常）", "0xC0000096 (privileged instruction)")))
        precondition(exitDetail(0xc000001d).contains(deckText("0xC000001D（非法指令）", "0xC000001D (illegal instruction)")))
        precondition(exitDetail(0xffff7001).contains(deckText("0xFFFF7001。", "0xFFFF7001.")))
        func notice(_ hold: SteamOwnedLibrary.CloudHold) -> LibraryModel.CloudNotice {
            let result = NoticeView().cloudNotice(4321, name: "测试游戏", hold: hold)
            precondition(result.appID == 4321 && result.title.contains(deckText("云存档", "Steam Cloud")))
            precondition(result.message.contains(deckText("《测试游戏》", "测试游戏")) && !result.message.contains("BCD"))
            return result
        }
        let sync = notice(.syncing)
        let stale = notice(.stale)
        precondition(sync.kind == .syncing && sync.kind == stale.kind)
        precondition(sync.title == stale.title && sync.message == stale.message)
        let conflict = notice(.conflict(3))
        precondition(conflict.kind == .conflict && conflict.message.contains(deckText("3 份", "disagree on 3")))
        let reason = SteamError.transportFailed(domain: NSURLErrorDomain, code: -1001)
        let timeout = notice(.unchecked(reason.localizedDescription))
        precondition(timeout.kind == .unchecked && timeout.message.contains("-1001"))
        precondition(!timeout.message.contains(deckText("离线启动", "offline")))
        DockOffline.networkDown = true
        precondition(notice(.unchecked(nil)).message.contains(deckText("离线启动", "offline")))
        DockOffline.accountSaved = true
        precondition(!notice(.unchecked(nil)).message.contains(deckText("离线启动", "offline")))
        precondition(SteamError.logonDenied(5).localizedDescription.contains(deckText("重新登录", "Sign in again")))
        precondition(SteamError.logonDenied(42).localizedDescription.contains(deckText("错误码 42", "code 42")))
        let refused = SteamError.contentRefused(403).localizedDescription
        precondition(refused.contains("HTTP 403") && !refused.contains("BCD"))
        let storage = SteamError.insufficientDiskSpace(needed: 2_500_000_000, available: 1_000_000_000)
        precondition(storage.localizedDescription.contains("2.5 GB") && storage.localizedDescription.contains("1.0 GB"))
        print("PASS Steam launcher cloud retries, notices and localized errors")
    }
}
