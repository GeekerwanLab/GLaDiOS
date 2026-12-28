// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import DeckCore

final class MetalBackendTests: XCTestCase {
    func testDefaultAndDisabledValuesStayOnMetal3() {
        for raw in [nil, "", "   ", "0", "off", "OFF", "false", "no", "invalid", "2"] {
            XCTAssertFalse(DeckMetalBackend.isExperimentalEnabled(raw), "Expected Metal 3 for \(String(describing: raw))")
        }
        XCTAssertNil(DeckMetalBackend.configValue(forExperimentalEnabled: false))
    }

    func testExperimentalEnabledValues() {
        for raw in ["1", "on", "ON", "true", "True", "yes", "YES", "AUTO", " auto ", " yes ", "\tauto\n"] {
            XCTAssertTrue(DeckMetalBackend.isExperimentalEnabled(raw), "Expected Metal 4 for \(raw)")
        }
        XCTAssertEqual(DeckMetalBackend.configValue(forExperimentalEnabled: true), "auto")
    }

    func testRequiresConfirmationForAllConfigEntryPoints() {
        XCTAssertTrue(DeckMetalBackend.requiresConfirmation(key: "mtl4-backend", value: "auto"))
        XCTAssertTrue(DeckMetalBackend.requiresConfirmation(key: " mtl4-backend ", value: "True"))
        XCTAssertTrue(DeckMetalBackend.requiresConfirmation(key: "env.MADEIRA_MTL4", value: "yes"))
        XCTAssertTrue(DeckMetalBackend.requiresConfirmation(key: "env.madeira_mtl4", value: "1"))
        XCTAssertFalse(DeckMetalBackend.requiresConfirmation(key: "mtl4-backend", value: "0"))
        XCTAssertFalse(DeckMetalBackend.requiresConfirmation(key: "mtl4-backend", value: "off"))
        XCTAssertFalse(DeckMetalBackend.requiresConfirmation(key: "mtl4-backend", value: nil))
        XCTAssertFalse(DeckMetalBackend.requiresConfirmation(key: "fence-chain", value: "1"))
    }

    func testEffectivePrecedenceAndSummary() {
        XCTAssertFalse(DeckMetalBackend.effectiveEnabled(values: [:]))
        XCTAssertEqual(DeckMetalBackend.effectiveSummary(values: [:]), DeckLanguage.isChinese ? "当前配置：已优化的 Metal 3（默认）" : "Active backend · Optimized Metal 3 (default)")

        XCTAssertTrue(DeckMetalBackend.effectiveEnabled(values: ["mtl4-backend": "auto"]))
        XCTAssertTrue(DeckMetalBackend.effectiveSummary(values: ["mtl4-backend": "auto"]).contains("mtl4-backend"))

        XCTAssertFalse(DeckMetalBackend.effectiveEnabled(values: ["mtl4-backend": "off"]))
        XCTAssertTrue(DeckMetalBackend.effectiveSummary(values: ["mtl4-backend": "off"]).contains("Metal 3"))

        XCTAssertTrue(DeckMetalBackend.effectiveEnabled(values: ["mtl4-backend": "0", "env.MADEIRA_MTL4": "true"]))
        XCTAssertTrue(DeckMetalBackend.effectiveSummary(values: ["mtl4-backend": "0", "env.MADEIRA_MTL4": "true"]).contains("env.MADEIRA_MTL4"))

        XCTAssertFalse(DeckMetalBackend.effectiveEnabled(values: ["mtl4-backend": "auto", "env.MADEIRA_MTL4": "0"]))
        XCTAssertTrue(DeckMetalBackend.effectiveSummary(values: ["mtl4-backend": "auto", "env.MADEIRA_MTL4": "0"]).contains("Metal 3"))
    }

    func testWarningCopyCommunicatesMetal3DefaultAndDevOnlyStatus() {
        XCTAssertEqual(DeckMetalBackend.key, "mtl4-backend")
        XCTAssertTrue(DeckMetalBackend.title.contains(DeckLanguage.isChinese ? "实验性" : "Experimental"))
        for text in [DeckMetalBackend.warning, DeckMetalBackend.confirmMessage] {
            XCTAssertTrue(text.contains("Metal 3"))
            XCTAssertTrue(text.contains(DeckLanguage.isChinese ? "初级阶段" : "early development"))
            XCTAssertTrue(text.contains(DeckLanguage.isChinese ? "仅供开发" : "only for development"))
        }
    }
}
