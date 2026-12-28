// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class InstallSummaryTests: XCTestCase {
    private var report: [String: Any] {
        ["manual": true, "written": true, "jitHelper": true, "memoryHost": false,
         "memoryLimit": false, "extendedVA": true, "frameGenerationFX": false,
         "transport": "companion", "packetTunnel": false]
    }

    private func summary(_ report: [String: Any]) -> String {
        var values: [String] = []
        XCTAssertEqual(DeckInstallSummary.copy(report) { values.append($0); return true }, .copied)
        XCTAssertEqual(values.count, 1)
        return values.first ?? ""
    }

    func testAllowListAndBuildLabels() throws {
        let plain = summary(report)
        let chinese = plain.contains("安装自检")
        XCTAssertEqual(DeckInstallSummary.title, chinese ? "复制自检摘要" : "Copy Check Summary")
        XCTAssertEqual(plain, chinese ? """
        GLaDiOS · 安装自检
        JIT 助手 · 已安装
        内存助手 · 未检测到
        VPN 通道 · 外置或手动
        提高内存上限 · 未授权
        扩展虚拟地址 · 已授权
        MetalFX 帧生成 · 不支持
        未测试 JIT 或游戏运行。
        """ : """
        GLaDiOS · Installation Check
        JIT helper · Installed
        Memory helper · Not detected
        VPN mode · External or manual
        Increased memory limit · Not granted
        Extended virtual addressing · Granted
        MetalFX frame generation · Unsupported
        JIT and games were not tested.
        """)
        var input = report
        for key in ["check", "panel", "desktopBase", "newGameDefault", "profileMemoryLimit",
                    "processLimitMiB", "deviceID", "log", "path", "certificate", "future"] {
            input[key] = "/private/secret\nextra"
        }
        for tag in ["dev01", "gladios00", "gladios+1", "gladios04\n", "gladios０４", "gladios04/secret"] {
            input["build"] = tag
            XCTAssertEqual(summary(input), plain)
        }
        let newline = try XCTUnwrap(plain.firstIndex(of: "\n"))
        for tag in ["gladios01", "gladios04", "gladios10", "gladios99"] {
            input["build"] = tag
            var expected = plain
            expected.insert(contentsOf: " · \(tag)", at: newline)
            XCTAssertEqual(summary(input), expected)
        }
    }

    func testIncompleteOrAutomaticReportCannotWrite() {
        var writes = 0
        func rejected(_ input: [String: Any]?) {
            XCTAssertEqual(DeckInstallSummary.copy(input) { _ in writes += 1; return true }, .incomplete)
        }
        rejected(nil)
        for key in report.keys {
            var input = report
            input[key] = nil
            rejected(input)
            for invalid: Any in [NSNull(), "private", 1, NSNumber(value: 0)] {
                input[key] = invalid
                rejected(input)
            }
        }
        var automatic = report
        automatic["manual"] = false
        rejected(automatic)
        XCTAssertEqual(writes, 0)
    }

    func testRetryUsesFreshFlagsEvenIfCachingFailed() {
        var input = report
        var first = ""
        XCTAssertEqual(DeckInstallSummary.copy(input) { first = $0; return false }, .unconfirmed)
        input["written"] = false
        input["packetTunnel"] = true
        let second = summary(input)
        let chinese = first.contains("安装自检")
        XCTAssertTrue(second.contains(chinese ? "本机缓存写入失败" : "Couldn’t cache"))
        XCTAssertTrue(second.contains(chinese ? "扩展配置不一致" : "Extension configuration mismatch"))
        input["transport"] = "embedded"
        input["written"] = true
        let third = summary(input)
        XCTAssertTrue(third.contains(chinese ? "内置" : "Built-in"))
        XCTAssertEqual(third.split(separator: "\n").count, 8)
    }
}
