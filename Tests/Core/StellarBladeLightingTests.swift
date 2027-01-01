// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class StellarBladeLightingTests: XCTestCase {
    private typealias Lighting = DeckStellarBladeLighting
    private let original = Data("[Core.System]\r\nPaths=../../../Engine/Content\r\n\r\n".utf8)
    private let section = Data("[SystemSettings]\r\nr.DistanceFieldAO=0\r\nr.TranslucentLightingVolume=0\r\n\r\n".utf8)

    private func withFiles(_ body: (Lighting, URL, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents")
        let support = root.appendingPathComponent("Support")
        let file = documents.appendingPathComponent(Lighting.path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try body(Lighting(documents: documents, support: support), file, support.appendingPathComponent(Lighting.backup))
    }

    func testNoWriteOnInspectionAndReversibleDisplayChoice() throws {
        try withFiles { option, file, backup in
            XCTAssertEqual(option.state, .missing)
            XCTAssertFalse(option.setEnabled(true))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            try original.write(to: file)
            XCTAssertEqual(option.state, .off)
            XCTAssertTrue(option.setEnabled(false))
            XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
            for _ in 0..<2 {
                XCTAssertTrue(option.setEnabled(true))
                XCTAssertEqual(option.state, .on)
                XCTAssertTrue(option.setEnabled(true))
                XCTAssertEqual(try Data(contentsOf: backup), original)
                XCTAssertEqual(try Data(contentsOf: file), original + section)
                XCTAssertTrue(option.setEnabled(false))
                XCTAssertEqual(try Data(contentsOf: file), original)
            }
        }
    }

    func testPreservesUTF8BOMAndLineEndings() throws {
        let base = Data("\u{feff}[Core.System]\n; 保留".utf8)
        let fixed = try XCTUnwrap(Lighting.corrected(base))
        XCTAssertTrue(fixed.starts(with: base))
        XCTAssertEqual(String(decoding: fixed.dropFirst(base.count), as: UTF8.self),
                       "\n[SystemSettings]\nr.DistanceFieldAO=0\nr.TranslucentLightingVolume=0\n\n")
    }

    func testSkipsCustomSectionsAndInvalidOrOversizedInput() {
        for custom in ["[ SystemSettings ]", "[SYSTEMSETTINGS]", "r.DistanceFieldAO = 1",
                       "R.TranslucentLightingVolume=1", "a\0b"] {
            XCTAssertNil(Lighting.corrected(original + Data(custom.utf8)), custom)
        }
        XCTAssertNil(Lighting.corrected(Data("unknown".utf8)))
        XCTAssertNil(Lighting.corrected(original + Data([0xff])))
        XCTAssertNil(Lighting.corrected(original + Data(repeating: 0x20, count: 65_535 - original.count)))
    }

    func testNeverOverwritesNewEditsOrAnActiveSession() throws {
        try withFiles { option, file, backup in
            let marker = option.support.appendingPathComponent("bcd-session-open.json")
            try original.write(to: file)
            try Data().write(to: marker)
            XCTAssertEqual(option.state, .busy)
            XCTAssertFalse(option.setEnabled(true))
            XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
            try FileManager.default.removeItem(at: marker)
            XCTAssertTrue(option.setEnabled(true))
            try Data().write(to: marker)
            XCTAssertFalse(option.setEnabled(false))
            try FileManager.default.removeItem(at: marker)
            let edited = original + section + Data("r.Custom=1\r\n".utf8)
            try edited.write(to: file)
            XCTAssertEqual(option.state, .custom)
            XCTAssertFalse(option.setEnabled(false))
            XCTAssertFalse(option.setEnabled(true))
            XCTAssertEqual(try Data(contentsOf: file), edited)
            XCTAssertEqual(try Data(contentsOf: backup), original)
        }
    }

    func testRejectsRedirectsHardLinksAndForeignBackups() throws {
        try withFiles { option, file, backup in
            let fm = FileManager.default
            let other = option.documents.appendingPathComponent("other")
            try original.write(to: other)
            try fm.createSymbolicLink(at: file, withDestinationURL: other)
            XCTAssertFalse(option.setEnabled(true))
            try fm.removeItem(at: file)
            try fm.linkItem(at: other, to: file)
            XCTAssertFalse(option.setEnabled(true))
            try fm.removeItem(at: file)
            try original.write(to: file)
            try fm.createSymbolicLink(at: backup, withDestinationURL: other)
            XCTAssertFalse(option.setEnabled(true))
            try fm.removeItem(at: backup)
            try Data("foreign".utf8).write(to: backup)
            XCTAssertFalse(option.setEnabled(true))
            XCTAssertEqual(try Data(contentsOf: backup), Data("foreign".utf8))
            XCTAssertEqual(try Data(contentsOf: other), original)
            try fm.removeItem(at: backup)
            let folder = file.deletingLastPathComponent()
            let moved = folder.appendingPathExtension("old")
            try fm.moveItem(at: folder, to: moved)
            try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
            XCTAssertFalse(option.setEnabled(true))
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
    }
}
