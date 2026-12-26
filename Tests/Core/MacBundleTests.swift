// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import MachO
import XCTest
@testable import DeckCore

final class MacBundleTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let script = Data("#!/bin/sh\n".utf8)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    // Only the header and a platform command. No code or executable permissions.
    private func image(cpu: cpu_type_t = CPU_TYPE_ARM64, platform: Int32 = PLATFORM_MACOS,
                       type: Int32 = MH_EXECUTE) -> Data {
        let size = UInt32(MemoryLayout<build_version_command>.size)
        let subtype = cpu == CPU_TYPE_ARM64 ? CPU_SUBTYPE_ARM64_ALL : CPU_SUBTYPE_X86_64_ALL
        let header = mach_header_64(magic: MH_MAGIC_64, cputype: cpu, cpusubtype: subtype,
                                    filetype: UInt32(type), ncmds: 1, sizeofcmds: size, flags: 0, reserved: 0)
        let command = build_version_command(cmd: UInt32(LC_BUILD_VERSION), cmdsize: size,
                                            platform: UInt32(platform), minos: 13 << 16, sdk: 13 << 16, ntools: 0)
        return withUnsafeBytes(of: header) { Data($0) } + withUnsafeBytes(of: command) { Data($0) }
    }

    private func declareMain(in app: URL) throws -> URL {
        let contents = app.appendingPathComponent("Contents")
        let binaries = contents.appendingPathComponent("MacOS")
        try FileManager.default.createDirectory(at: binaries, withIntermediateDirectories: true)
        let main = binaries.appendingPathComponent("启动 Game")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": main.lastPathComponent],
                                                       format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        return main
    }

    func testAppScanFollowsDeclaredMainWithoutFallingBackToHelpers() throws {
        let app = root.appendingPathComponent("Game.APP")
        let main = try declareMain(in: app)
        try image().write(to: app.appendingPathComponent("Contents/MacOS/Game"))
        try image(cpu: CPU_TYPE_X86_64).write(to: root.appendingPathComponent("helper"))
        XCTAssertNil(DeckMacBundle.installedArchitecture(in: root))

        // The catalog treats a non-nil reason as confirmed incompatibility.
        let cases: [(Data, DeckMacBundle.Architecture, Bool)] = [
            (image(platform: PLATFORM_IOS), .unknown, false),
            (script, .script, true),
            (image(cpu: CPU_TYPE_X86_64), .intel64, true),
            (image(), .apple, false)
        ]
        for (data, expected, incompatible) in cases {
            try data.write(to: main)
            let result = try XCTUnwrap(DeckMacBundle.installedArchitecture(in: root))
            XCTAssertEqual(result, expected)
            XCTAssertEqual(result.reason != nil, incompatible, expected.rawValue)
        }
    }

    func testTwoVisibleAppsAreAmbiguousEvenWithMatchingArchitectures() throws {
        let app = root.appendingPathComponent("Game.app")
        try image().write(to: declareMain(in: app))
        let hidden = root.appendingPathComponent(".Backup.app")
        try FileManager.default.copyItem(at: app, to: hidden)
        XCTAssertEqual(DeckMacBundle.installedArchitecture(in: root), .apple)
        try FileManager.default.moveItem(at: hidden, to: root.appendingPathComponent("Backup.app"))
        XCTAssertNil(DeckMacBundle.installedArchitecture(in: root))
    }

    func testStandaloneScanOnlyCountsRecognizableTopLevelFiles() throws {
        let tools = root.appendingPathComponent("Tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: false)
        let helper = tools.appendingPathComponent("helper")
        try script.write(to: helper)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: helper)
        try script.write(to: root.appendingPathComponent(".hidden.sh"))
        try script.write(to: root.appendingPathComponent("example.txt"))
        try Data("# comment\n".utf8).write(to: root.appendingPathComponent("README"))
        try image(platform: PLATFORM_IOS).write(to: root.appendingPathComponent("mobile"))
        XCTAssertNil(DeckMacBundle.installedArchitecture(in: root))

        let launcher = root.appendingPathComponent("Launch.SH")
        try script.write(to: launcher)
        XCTAssertEqual(DeckMacBundle.installedArchitecture(in: root), .script)
        try image().write(to: root.appendingPathComponent("Game.BIN"))
        XCTAssertNil(DeckMacBundle.installedArchitecture(in: root))
        try FileManager.default.removeItem(at: launcher)
        XCTAssertEqual(DeckMacBundle.installedArchitecture(in: root), .apple)
    }

    func testStandaloneLimitCountsCandidatesBeforeReadingHeaders() throws {
        try script.write(to: root.appendingPathComponent("launch"))
        try script.write(to: root.appendingPathComponent("notes.txt"))
        for i in 1...31 {
            try Data().write(to: root.appendingPathComponent("data\(i).bin"))
        }
        XCTAssertEqual(DeckMacBundle.installedArchitecture(in: root), .script)
        try Data().write(to: root.appendingPathComponent("extra.bin"))
        XCTAssertNil(DeckMacBundle.installedArchitecture(in: root))
    }

    func testMacPluginsAreLibrariesButNeverLaunchers() throws {
        let file = root.appendingPathComponent("Plugin")
        for type in [MH_BUNDLE, MH_DYLIB] {
            try image(type: type).write(to: file)
            XCTAssertTrue(DeckMacBundle.isArmMacLibrary(file))
            XCTAssertEqual(DeckMacBundle.architecture(of: file), .unknown)
            try image(platform: PLATFORM_IOS, type: type).write(to: file)
            XCTAssertFalse(DeckMacBundle.isArmMacLibrary(file))
            try image(cpu: CPU_TYPE_X86_64, type: type).write(to: file)
            XCTAssertFalse(DeckMacBundle.isArmMacLibrary(file))
        }
    }

    func testLegacyIntelNeedsACompleteMacMinimumVersionCommand() throws {
        // A 32-bit i386 executable targeting macOS 10.6 predates LC_BUILD_VERSION.
        let words: [UInt32] = [
            MH_MAGIC, UInt32(CPU_TYPE_I386), 3, UInt32(MH_EXECUTE), 1, 16, 0,
            UInt32(LC_VERSION_MIN_MACOSX), 16, 0x000a0600, 0x000a0600
        ]
        let header = words.withUnsafeBytes { Data($0) }
        try header.write(to: root.appendingPathComponent("Game"))
        let result = try XCTUnwrap(DeckMacBundle.installedArchitecture(in: root))
        XCTAssertEqual(result, .intel32)
        XCTAssertNotNil(result.reason)

        // A partial download or a conflicting CPU in the fat table is inconclusive.
        XCTAssertEqual(header.withUnsafeBytes { DeckMacBundle.thin($0, expecting: CPU_TYPE_I386) }, .intel32)
        XCTAssertEqual(header.dropLast().withUnsafeBytes { DeckMacBundle.thin($0) }, .unknown)
        XCTAssertEqual(header.withUnsafeBytes { DeckMacBundle.thin($0, expecting: CPU_TYPE_X86_64) }, .unknown)
    }

    func testUniversalScanDoesNotReportIntelOnlyWhenArmSliceTargetsIOS() throws {
        let file = root.appendingPathComponent("Game")
        let intel = image(cpu: CPU_TYPE_X86_64)
        try intel.write(to: file)
        XCTAssertEqual(DeckMacBundle.architecture(of: file), .intel64)

        // Big-endian fat_arch entries, aligned to 4 KiB and 16 KiB respectively.
        func universal(_ arm: Data) -> Data {
            let table: [UInt32] = [
                FAT_MAGIC, 2,
                UInt32(CPU_TYPE_X86_64), UInt32(CPU_SUBTYPE_X86_64_ALL), 4096, UInt32(intel.count), 12,
                UInt32(CPU_TYPE_ARM64), UInt32(CPU_SUBTYPE_ARM64_ALL), 16384, UInt32(arm.count), 14
            ]
            var data = table.map(\.bigEndian).withUnsafeBytes { Data($0) }
            data.count = 4096
            data.append(intel)
            data.count = 16384
            data.append(arm)
            return data
        }
        try universal(image(platform: PLATFORM_IOS)).write(to: file)
        XCTAssertEqual(DeckMacBundle.architecture(of: file), .unknown)
        try universal(image()).write(to: file)
        XCTAssertTrue(DeckMacBundle.isArmMacExecutable(file))
        XCTAssertFalse(DeckMacBundle.isArmMacLibrary(file))
    }
}
