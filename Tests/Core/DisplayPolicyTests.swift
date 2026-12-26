import XCTest
@testable import DeckCore

final class DisplayPolicyTests: XCTestCase {
    typealias D = DeckDisplayPolicy

    func testNativeHalfAndPortraitAreIdentical() {
        for (w,h) in [(1512,2316),(2316,1512)] {
            let panel = CGSize(width:w, height:h)
            let chosen = D.recommended(panel, memory:8 << 30)
            XCTAssertEqual(chosen.value, "1158x756")
            XCTAssertEqual(D.recommended(panel, memory:12 << 30),chosen)
            XCTAssertEqual(D.landscape(panel)?.value, "2316x1512")
        }
    }

    func testProAndExplicitGameModes() {
        for memory: UInt64 in [8 << 30, 16 << 30] {
            let mode = D.recommended(.init(width: 1668, height: 2420), memory: memory)
            XCTAssertEqual(mode.value, "1210x834")
            XCTAssertEqual(mode.w * 1668, mode.h * 2420)
        }
        XCTAssertEqual(D.game("320x240")?.value, "320x240")
        XCTAssertEqual(D.game(" 4096 X 4096 ")?.value, "4096x4096")
        for invalid in ["1280xx720","1920x1080x","x1280x720","0x720","960x239","4097x240",D.followPanel] {
            XCTAssertNil(D.game(invalid))
        }
    }

    func testPhonesAndFourByThree() {
        XCTAssertEqual(D.recommended(.init(width:1179,height:2556),memory:8 << 30).value, "1560x720")
        XCTAssertEqual(D.recommended(.init(width:1920,height:1080),memory:6 << 30).value, "1280x720")
        XCTAssertEqual(D.recommended(.init(width:2048,height:2732),memory:12 << 30).value, "1366x1024")
        let small = D.recommended(.init(width:1334,height:750),memory:3 << 30)
        XCTAssertLessThanOrEqual(small.w * small.h,720000)
    }

    func testModeBoundsAndRounding() {
        for mem:UInt64 in [0,3 << 30,6 << 30,8 << 30,12 << 30,24 << 30] {
            for h in stride(from: 720, through: 3456, by: 37) {
                for shape in [1.0, 4/3.0, 1.53, 16/9.0, 2.164, 2.35, 3.0] {
                    let w = Int(Double(h)*shape)
                    let mode = D.recommended(.init(width:w,height:h),memory:mem)
                    XCTAssertTrue((640...min(w,3840)).contains(mode.w))
                    XCTAssertTrue((360...min(h,2160)).contains(mode.h))
                    XCTAssertTrue(mode.h.isMultiple(of:2) && mode.w.isMultiple(of:2))
                    XCTAssertLessThanOrEqual(mode.h * mode.w, D.ceiling(mem))
                    XCTAssertLessThan(abs(Double(mode.w * h) / Double(mode.h * w) - 1),0.005)
                }
            }
        }
    }

    func testBadGeometryAndDesktopOverride() {
        for panel in [CGSize.zero, CGSize(width:0,height:1200), CGSize(width:CGFloat.nan,height:1000),
                      CGSize(width:2200,height:CGFloat.infinity), CGSize(width:8192,height:40)] {
            XCTAssertEqual(D.recommended(panel),D.fallback)
        }
        let defaultMode = D.Mode(w:1158,h:756)
        XCTAssertEqual(D.desktop(" 1600 X 900 ",automatic:defaultMode).value,"1600x900")
        for invalid in [nil,"","0x0","9999x9999","1x1","1280xx720","1920x1080x","x1280x720","abc"] as [String?] {
            XCTAssertEqual(D.desktop(invalid,automatic:defaultMode),defaultMode)
        }
    }

    func testLowMemoryReducesOnlyCachedArtwork() {
        let panel = CGSize(width:2316,height:1512)
        XCTAssertEqual(D.artBudget(panel,memory:4 << 30),2316*1512*4)
        XCTAssertEqual(D.artBudget(panel,memory:8 << 30),2316*1512*6)
        XCTAssertLessThanOrEqual(D.artBudget(.init(width:5120,height:2880)),40 << 20)
    }
}
