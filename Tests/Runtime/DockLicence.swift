// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main
enum DockLicence {
    static func main() {
        func parse(_ lines: [String], result: Int? = 34) -> MadeiraDock.Report {
            let end = result.map { ["probe-result=\($0)"] } ?? []
            let text = (lines + end).map { "[steam-host] ml1830 \($0)\r\n" }.joined()
            return MadeiraDock.parseReport(Data(text.utf8))
        }
        let signedIn = "session-authenticated-online=1"
        let count = "session-timeout-subscription-count="
        let online = "session-timeout-still-online="
        let listed = "session-timeout-app-listed="
        let missing = [signedIn, online + "1", listed + "0"]
        let snapshot = missing + [count + "3"]
        for size in [1, 3, 65535] {
            let report = parse(missing + [count + String(size)])
            precondition(report.result == 34 && report.failure?.contains(deckText("本次返回的许可列表", "license list didn’t include")) == true)
            precondition(report.failure?.contains(deckText("当前账号", "current account")) == true && report.failure?.contains(deckText("已安装的版本", "installed edition")) == true)
        }
        let generic = parse([signedIn]).failure
        precondition(generic?.contains("license check") == true)
        for index in 1..<snapshot.count {
            var partial = snapshot
            partial.remove(at: index)
            precondition(parse(partial).failure == generic)
        }
        for size in ["-1", "0", "65536", "65537", "unknown", "2147483648"] {
            precondition(parse(missing + [count + size]).failure == generic)
        }
        for field in [online + "0", listed + "1", listed + "-1", "session-requested-app-listed=1",
                      "session-requested-app-entitled=1"] {
            precondition(parse(snapshot + [field]).failure == generic)
        }
        let signedOut = Array(snapshot.dropFirst())
        precondition(parse(signedOut).failure == parse([]).failure)
        let expired = ["session-connection-result=15"]
        precondition(parse(signedOut + expired).failure == parse(expired).failure)
        precondition(parse(snapshot, result: 0).failure == nil)
        precondition(parse(snapshot, result: 35).failure == parse([], result: 35).failure)
        let wait = "launch-session-wait=1", busy = "launch-client-error=35"
        for fields in [snapshot, [wait], [busy], [wait, "launch-client-error=34"]] {
            precondition(MadeiraDock.sessionWait(parse(fields, result: nil)) == nil)
        }
        let notice = MadeiraDock.sessionWait(parse([wait, busy], result: nil))
        precondition(notice?.contains(deckText("其他设备", "another session")) == true && notice?.contains(deckText("3 分钟", "3 minutes")) == true)
        print("PASS Steam launcher licence notices for complete, partial and conflicting reports")
    }
}
