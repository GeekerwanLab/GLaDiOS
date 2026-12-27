// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import MachO
import XCTest
@testable import DeckCore

final class MacStandaloneScanTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let script = Data("#!/bin/sh\n".utf8)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func image(cpu: cpu_type_t = CPU_TYPE_ARM64, type: Int32 = MH_EXECUTE,
                       platform: Int32 = PLATFORM_MACOS) -> Data {
        let subtype = cpu == CPU_TYPE_ARM64 ? CPU_SUBTYPE_ARM64_ALL : CPU_SUBTYPE_X86_64_ALL
        let size = UInt32(MemoryLayout<build_version_command>.size)
        let words: [UInt32] = [
            MH_MAGIC_64, UInt32(cpu), UInt32(subtype), UInt32(type), 1, size, 0, 0,
            UInt32(LC_BUILD_VERSION), size, UInt32(platform), 13 << 16, 13 << 16, 0
        ]
        return words.withUnsafeBytes { Data($0) }
    }

    func testMacExecutableWithAnotherExtensionMakesScriptAmbiguous() throws {
        for (name, launcher, cpu) in [("MyGame.osx64", "uninstall.sh", CPU_TYPE_ARM64),
                                      ("Game.custom", "Launch", CPU_TYPE_X86_64)] {
            let file = root.appendingPathComponent(name)
            let shell = root.appendingPathComponent(launcher)
            try image(cpu: cpu).write(to: file)
            XCTAssertNil(DeckMacBundle.installedArchitecture(in: root), name)
            try script.write(to: shell)
            XCTAssertNil(DeckMacBundle.installedArchitecture(in: root), name)
            try FileManager.default.removeItem(at: file)
            XCTAssertEqual(DeckMacBundle.installedArchitecture(in: root), .script, launcher)
            try FileManager.default.removeItem(at: shell)
        }
    }

    func testScriptIgnoresOtherScriptsAndNonLaunchableImagesWithExtraExtensions() throws {
        try script.write(to: root.appendingPathComponent("Launch.SH"))
        try script.write(to: root.appendingPathComponent("example.txt"))
        try image(type: MH_DYLIB).write(to: root.appendingPathComponent("Plugin.dylib"))
        try image(platform: PLATFORM_IOS).write(to: root.appendingPathComponent("Mobile.custom"))
        try image().write(to: root.appendingPathComponent("Other.exe"))
        let hidden = root.appendingPathComponent(".Backup.osx64")
        try image().write(to: hidden)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.osx64"),
                                                   withDestinationURL: hidden)
        XCTAssertEqual(DeckMacBundle.installedArchitecture(in: root), .script)
    }

    func testConflictInLastAvailableProbeSlot() throws {
        try script.write(to: root.appendingPathComponent("Launch.sh"))
        for i in 1...30 {
            try Data().write(to: root.appendingPathComponent("data\(i).bin"))
        }
        try Data().write(to: root.appendingPathComponent(".hidden"))
        try image().write(to: root.appendingPathComponent("Game.custom"))
        XCTAssertNil(DeckMacBundle.installedArchitecture(in: root))
    }
}
