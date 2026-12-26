import XCTest
@testable import DeckCore

final class LaunchProfileTests: XCTestCase {
    func testPhantomAlternatePairRequiresTheNewLeaseAndAWholePool() {
        let text = "edition=1023-local-test\nstate=ready\npbzFit=room\npbzHeldMiB=480\n"
            + "pbzStagedMiB=624\npbzLowerMiB=624\npbzUpperMiB=520\npbzLeadMiB=240\n"
        func profile(_ extra: String) -> DeckLaunchProfile {
            DeckLaunchProfile(text + extra, steamID: DeckPoolLayout.phantomID)
        }
        XCTAssertTrue(profile("").shortMain)
        let hold = "pbzPairTailMiB=272\n"
        let valid = profile(hold)
        XCTAssertTrue(valid.tested && valid.split && valid.leased)
        XCTAssertEqual(valid.mainMiB, 448)
        XCTAssertEqual(valid.codeMiB, 592)
        XCTAssertTrue(valid.detail.contains("176 + 272"))
        for invalid in ["pbzStagedMiB=399", "pbzPairTailMiB=271", "pbzPairTailMiB=280",
                        "pbzLeadMiB=175", "pbzUpperMiB=511", "pbzUpperMiB=447",
                        "pbzHeldMiB=479", "pbzFit=blocked", "state=starting"] {
            XCTAssertFalse(profile(hold + invalid).tested, invalid)
        }
    }

    func testSeparateSteamWindowsAndDoNotConfuseReservationsWithRAM() {
        let text = "edition=1023-local-test\nfit=blocked\nstackOverlap=true\npbzFit=room\npbzHeldMiB=480\n"
            + "pbzStagedMiB=624\npbzLowerMiB=624\npbzUpperMiB=524\npbzLeadMiB=272\nstate=ready"
        func pbz(_ data: String) -> DeckLaunchProfile { DeckLaunchProfile(data, steamID:4115450) }
        XCTAssertTrue(DeckLaunchProfile(text).stackOverlap)
        XCTAssertTrue(pbz(text).tested)
        XCTAssertNil(pbz(text).mainMiB)
        XCTAssertEqual(pbz(text).codeMiB,592)
        XCTAssertFalse(pbz(text).stackOverlap)
        XCTAssertTrue(pbz(text + "\npbzLeadMiB=240").shortMain)
        XCTAssertTrue(pbz(text + "\npbzStagedMiB=0").caution)
        XCTAssertFalse(pbz(text + "\npbzLeadMiB=9000").tested)
        XCTAssertFalse(pbz(text + "\npbzStagedMiB=625").tested)
        XCTAssertEqual(pbz(text + "\nstate=starting").image,.measuring)
        let blocked = pbz(text + "\npbzFit=blocked\npbzStack=true")
        XCTAssertTrue(blocked.caution && blocked.detail.contains("480 MiB"))
        XCTAssertNil(DeckLaunchProfile(text,steamID:42).message)
        XCTAssertNil(pbz("edition=1023-local-test\nfit=room\nheldMiB=708").message)
    }

    func testSeparateRangePressureFromBlockedExecutable() {
        let base = "edition=1023-local-unit\nheldMiB=708\nreleased=true\nlowMiB=624\nhighMiB=266\n"
        XCTAssertEqual(DeckLaunchProfile(base + "fit=blocked").image, .busy)
        XCTAssertEqual(DeckLaunchProfile(base + "fit=tight").pool, .reduced)
        XCTAssertEqual(DeckLaunchProfile(base + "fit=room").pool, .reduced)
        XCTAssertEqual(DeckLaunchProfile(base + "fit=room\nstate=starting").image, .measuring)
        let good = base + "fit=room\nstagedMiB=480\nupperHoldMiB=280\nafterWindowMiB=708\nafterHighMiB=280\nafterLowMiB=480"
        XCTAssertTrue(DeckLaunchProfile(good).tested)
        XCTAssertFalse(DeckLaunchProfile(good + "\nafterLowMiB=399").tested)
        XCTAssertFalse(DeckLaunchProfile(good + "\nafterWindowMiB=707").tested)
        XCTAssertFalse(DeckLaunchProfile("fit=room\nlowMiB=4096").tested)
        XCTAssertNil(DeckLaunchProfile("").message)
    }
}
