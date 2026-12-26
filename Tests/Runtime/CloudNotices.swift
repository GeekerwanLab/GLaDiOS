// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main
enum CloudNotices {
    static func main() {
        precondition(exitDetail(0xc0000096).contains("0xC0000096（特权指令异常）"))
        precondition(exitDetail(0xc000001d).contains("0xC000001D（非法指令）"))
        precondition(exitDetail(0xffff7001).contains("0xFFFF7001。"))
        func notice(_ hold: SteamOwnedLibrary.CloudHold) -> LibraryModel.CloudNotice {
            let result = NoticeView().cloudNotice(4321, name: "测试游戏", hold: hold)
            precondition(result.appID == 4321 && result.title.contains("云存档"))
            precondition(result.message.contains("《测试游戏》") && !result.message.contains("BCD"))
            return result
        }
        let sync = notice(.syncing)
        precondition(sync.kind == .syncing && sync == notice(.stale))
        let conflict = notice(.conflict(3))
        precondition(conflict.kind == .conflict && conflict.message.contains("3 份"))
        let reason = SteamError.transportFailed(domain: NSURLErrorDomain, code: -1001)
        let timeout = notice(.unchecked(reason.localizedDescription))
        precondition(timeout.kind == .unchecked && timeout.message.contains("-1001"))
        precondition(!timeout.message.contains("离线启动"))
        DockOffline.networkDown = true
        precondition(notice(.unchecked(nil)).message.contains("离线启动"))
        DockOffline.accountSaved = true
        precondition(!notice(.unchecked(nil)).message.contains("离线启动"))
        precondition(SteamError.logonDenied(5).localizedDescription.contains("重新登录"))
        precondition(SteamError.logonDenied(42).localizedDescription.contains("错误码 42"))
        let refused = SteamError.contentRefused(403).localizedDescription
        precondition(refused.contains("HTTP 403") && !refused.contains("BCD"))
        let storage = SteamError.insufficientDiskSpace(needed: 2_500_000_000, available: 1_000_000_000)
        precondition(storage.localizedDescription.contains("2.5 GB") && storage.localizedDescription.contains("1.0 GB"))
        print("PASS Steam launcher cloud notices and localized errors")
    }
}
