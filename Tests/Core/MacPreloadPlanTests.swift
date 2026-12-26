// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

import XCTest
@testable import DeckCore

final class MacPreloadPlanTests: XCTestCase {
    private func wantedRanges(_ file: String, size: UInt64) -> [Range<UInt64>] {
        var ranges = DeckMacPacks.startup[file] ?? []
        ranges.append(0..<1)
        if let index = DeckMacPacks.indexBytes[file] { ranges.append((size - index)..<size) }
        return ranges
    }

    func testInterleavedChunksMatchLinearScan() throws {
        for (file, size) in DeckMacPacks.files {
            let plan = try XCTUnwrap(DeckMacPacks.preloadPlans[file])
            let wanted = wantedRanges(file, size: size)

            // Alternate between the front and back, crossing MiB boundaries.
            let step = (1 << 20) + 17
            let ranges = stride(from: UInt64(0), to: size, by: step).map { $0..<min(size, $0 + UInt64(step)) }
            let chunks = ranges.indices.map { i in
                ranges[i.isMultiple(of: 2) ? i / 2 : ranges.count - 1 - i / 2]
            }
            let expected = chunks.indices.filter { i in wanted.contains { $0.overlaps(chunks[i]) } }
            let selected = chunks.indices.filter { i in
                plan.includes(offset: chunks[i].lowerBound, length: UInt32(chunks[i].count))
            }
            XCTAssertEqual(selected, expected, file)
        }
    }

    func testChunkBoundariesAndUnknownFiles() throws {
        let unknown = DeckMacPacks.prefix + "unknown.pak"
        XCTAssertNil(DeckMacPacks.preloadPlans[unknown])
        XCTAssertFalse(DeckMacPacks.preload(unknown, offset: 0, length: 1))

        for (file, size) in DeckMacPacks.files {
            let plan = try XCTUnwrap(DeckMacPacks.preloadPlans[file])
            let wanted = wantedRanges(file, size: size)
            func check(_ offset: UInt64, _ length: UInt32) {
                let (end, overflow) = offset.addingReportingOverflow(UInt64(length))
                let expected = !overflow && end <= size && length > 0 && wanted.contains { $0.overlaps(offset..<end) }
                let detail = "\(file) at \(offset), length \(length)"
                XCTAssertEqual(plan.includes(offset: offset, length: length), expected, detail)
                XCTAssertEqual(DeckMacPacks.preload(file, offset: offset, length: length), expected, detail)
            }
            check(0, 0)
            check(size - 1, 1)
            check(size - 1, 2)
            check(size, 1)
            check(.max, .max)
            for span in wanted {
                if span.lowerBound > 0 {
                    check(span.lowerBound - 1, 1)
                    check(span.lowerBound - 1, 2)
                }
                check(span.upperBound - 1, 1)
                check(span.upperBound, 1)
            }
        }
    }
}
