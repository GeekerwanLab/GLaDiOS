// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class LanguageTests: XCTestCase {
    typealias Choice = DeckLanguage.Preference

    func testFollowsFirstDeviceLanguageIndependentlyOfRegion() {
        for language in ["zh", "zh-Hans-CN", "zh_Hant_TW", "ZH-hk", "zh-SG", "zh-Hans-US"] {
            XCTAssertEqual(Choice.system.resolve([language,"en"]), .chinese)
        }
        for languages in [[], ["en-CN", "zh-Hans"], ["es-US", "zh"], ["ja"], ["zhx"], [""]] {
            XCTAssertEqual(Choice.system.resolve(languages), .english)
        }
        XCTAssertEqual(Choice.chinese.resolve(["en-US"]), .chinese)
        XCTAssertEqual(Choice.english.resolve(["zh-Hant"]), .english)
    }

    func testSelectionSurvivesRelaunchAndFollowingSystemClearsOverride() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(Choice.read(from: defaults), .system)
        defaults.set("unknown", forKey: Choice.key)
        XCTAssertEqual(Choice.read(from: defaults), .system)
        defaults.set("schinese", forKey: "game-language")
        for choice in [Choice.chinese, .english, .system] {
            choice.save(to: defaults)
            let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
            XCTAssertEqual(Choice.read(from: reopened), choice)
            XCTAssertEqual(reopened.string(forKey: "game-language"), "schinese")
        }
        XCTAssertNil(defaults.object(forKey: Choice.key))
    }

    func testLocalizedCopyIsLazyAndKeepsValuesVerbatim() {
        let name = "用户 🚀.exe"
        var rendered = 0
        func label(_ text: String) -> String { rendered += 1; return text }
        XCTAssertEqual(deckText(label("打开 \(name)"), label("Open \(name)")),
                       DeckLanguage.isChinese ? "打开 用户 🚀.exe" : "Open 用户 🚀.exe")
        XCTAssertEqual(rendered, 1)
        XCTAssertEqual(DeckLanguage.sentences("A.", "", "B."), DeckLanguage.isChinese ? "A.B." : "A. B.")
    }

    func testExplicitLabelsDoNotChangeTheInterfacePreference() {
        let active = DeckLanguage.current
        let preference = DeckLanguage.preference
        XCTAssertEqual(deckText("内存与性能", "Memory & Performance", in: .chinese), "内存与性能")
        XCTAssertEqual(deckText("内存与性能", "Memory & Performance", in: .english), "Memory & Performance")
        XCTAssertEqual(DeckLanguage.current, active)
        XCTAssertEqual(DeckLanguage.preference, preference)
    }

    func testSavedTuningReasonsRenderInEitherLanguageWithoutRewritingHistory() {
        let stored = DeckTuneReason.allCases.map(\.archived)
        XCTAssertEqual(Set(stored).count, stored.count)
        for message in stored {
            XCTAssertEqual(DeckTuneReason.display(message, in: .chinese), message)
            let english = DeckTuneReason.display(message, in: .english)
            XCTAssertFalse(english.isEmpty)
            XCTAssertNil(english.range(of: "[一-鿿]", options: .regularExpression))
        }
        let legacy = "你标记了运行异常，已撤回试验并暂停探索。下次使用此前配置。"
        XCTAssertEqual(DeckTuneReason.display(legacy, in: .chinese), legacy)
        XCTAssertTrue(DeckTuneReason.display(legacy, in: .english).hasPrefix("You reported a problem."))
        let custom = "🚀.exe" + DeckTuneReason.paused.archived
        XCTAssertEqual(DeckTuneReason.display(custom, in: .english), custom)
        XCTAssertEqual(DeckTuneProfile.API.other.rawValue, "其他")
        XCTAssertEqual(DeckTuneProfile.API.other.title, DeckLanguage.isChinese ? "其他" : "Other")
    }

    func testOldFileReceiptsKeepRawOperationAndUnknownText() {
        let operation = DeckFilePlan.Record(title:"保存下载", created:Date(), changes:[])
        XCTAssertEqual(operation.title, "保存下载")
        XCTAssertEqual(operation.displayTitle, DeckLanguage.isChinese ? "保存下载" : "Save Download")
        let other = DeckFilePlan.Record(title:"用户 🚀.exe", created:Date(), changes:[])
        XCTAssertEqual(other.displayTitle, other.title)
    }
}
