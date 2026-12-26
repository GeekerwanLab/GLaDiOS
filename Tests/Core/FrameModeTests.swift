import XCTest
@testable import DeckCore

final class FrameModeTests: XCTestCase {
    typealias F = DeckFrameMode

    private func values(_ text: String) -> [String:String] {
        var result = [String:String]()
        for row in text.split(whereSeparator: \.isNewline) where !row.hasPrefix("#") {
            let pair = row.split(separator: "=", maxSplits: 1)
            if pair.count == 2 {
                result[pair[0].trimmingCharacters(in: .whitespaces)] = pair[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }

    func testVisibleOrderAndUnsupportedChoices() {
        let regular = F.choices(metal: true, video: true, lossless: true, current: .off)
        XCTAssertEqual(regular, [.off, .metal, .video2, .video4, .lossless2, .lossless3, .lossless4])
        XCTAssertEqual(F.choices(metal: false, video: false, lossless: false, current: .off), [.off])
        XCTAssertEqual(F.choices(metal: false, video: false, lossless: true, current: .metal),
                       [.off, .metal, .lossless2, .lossless3, .lossless4])
        XCTAssertEqual(F.choices(metal: true, video: true, lossless: false, current: .lossless3),
                       [.off, .metal, .video2, .video4, .lossless3])
    }

    func testSwitchEachPairWithGlobalOverridesAndNoStaleGenerators() {
        let globals = [[:], [F.metalKey:"1"], [F.losslessKey:"2"], [F.losslessKey:"3", F.metalKey:"1"]]
        let shared = "# do not remove\r\nlossless-flow = 1.33\r\nenv.MADEIRA_FRAMEGEN_GPU_GUARD = 93\r\nmetalfx-upscale = 1.5\r\n"
        for global in globals {
            for from in F.allCases {
                for to in F.allCases {
                    let source = from.updating(shared, global: global)
                    let output = to.updating(source, global: global)
                    let result = values(output)
                    XCTAssertEqual(F.selected(result, global: global), to)
                    XCTAssertTrue(output.hasPrefix(shared))
                    XCTAssertEqual(to.updating(output, global: global), output)
                    let metal = (result[F.metalKey] ?? global[F.metalKey]) == "1"
                    let video = result[F.videoKey].flatMap(Int.init)
                    let lossless = (result[F.losslessKey] ?? global[F.losslessKey]).flatMap(Int.init)
                    XCTAssertEqual(metal, to == .metal)
                    XCTAssertEqual(video, to.videoFrames)
                    XCTAssertEqual(lossless ?? 0, to.losslessFrames ?? 0)
                    if video != nil { XCTAssertEqual(result[F.presentKey], "1") }
                }
            }
        }
    }

    func testOldConflictsStayReadableAndExplicitMetalClearsOnlyModeLines() {
        let old = """
        # env.MADEIRA_FRAMEGEN = 1
        env.MADEIRA_FRAMEGEN = 1
        lossless-scaling = 3
         lossless-scaling = 1
        vt-interpolation = 3
        lossless-quality = 1
        env.MADEIRA_PRESENT_FX = 0
        """
        XCTAssertEqual(F.selected(values(old)), .lossless2)
        let changed = F.metal.updating(old)
        XCTAssertTrue(changed.contains("# env.MADEIRA_FRAMEGEN = 1"))
        XCTAssertEqual(values(changed), [F.metalKey:"1", "lossless-quality":"1", F.presentKey:"0"])
        XCTAssertEqual(F.off.updating(""), "")
        XCTAssertEqual(F.off.updating("env.MADEIRA_FRAMEGEN = 1\n"), "")
    }

    func testLiveSwitchRequiresAnExistingBackend() {
        for session in [F.Session.locked, .metal, .video(1), .video(3), .lossless] {
            for to in F.allCases {
                let allowed = session != .locked && (to == .off ||
                    (session == .metal && to == .metal) ||
                    (session == .video(1) && to == .video2) ||
                    (session == .video(3) && to == .video4) ||
                    (session == .lossless && to.losslessFrames != nil))
                XCTAssertEqual(session.accepts(to), allowed)
            }
        }
    }
}
