import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import DeckCore
final class ArtRetryTests: XCTestCase {
    func testFallbackRestoresCoverOnlyWhenDue() {
        let jpg = URL(string:"https://example.org/assets/primary.jpg")!
        let png = URL(string:"https://example.org/assets/primary.png")!
        let wide = URL(string:"https://example.org/assets/wide.jpg")!
        let order = [jpg,png,png,wide]
        var f = DeckArtRetry()
        f.failed([jpg],absent:true,now:0)
        f.failed([png],now:0)
        XCTAssertFalse(f.tryPreferred(before:jpg,in:order,now:1))
        XCTAssertFalse(f.tryPreferred(before:wide,in:order,now:15))
        XCTAssertTrue(f.tryPreferred(before:wide,in:order,now:20))
        XCTAssertEqual(f.candidates(order,now:20),[png,wide])
        XCTAssertFalse(f.tryPreferred(before:png,in:order,now:21))
        XCTAssertTrue(f.tryPreferred(before:png,in:order,now:3600))
        XCTAssertFalse(f.tryPreferred(before:jpg,in:order,now:3601))
    }

    func testFitForMissingPortraitAndHeroFocus() {
        let tall=CGSize(width:600,height:900), wide=CGSize(width:460,height:215)
        XCTAssertTrue(DeckArtLayout.letterbox(wide,in:2/3))
        XCTAssertFalse(DeckArtLayout.letterbox(tall,in:2/3))
        XCTAssertFalse(DeckArtLayout.letterbox(wide,in:1920/620))
        XCTAssertFalse(DeckArtLayout.letterbox(.zero,in:nil))
        XCTAssertFalse(DeckArtLayout.letterbox(tall,in:nil))
        let art=CGSize(width:1920,height:620), phone=CGSize(width:390,height:422)
        XCTAssertEqual(DeckArtLayout.heroOffset(image:art,frame:wide,shape:1920/620),0)
        XCTAssertEqual(DeckArtLayout.heroOffset(image:art,frame:phone,shape:2/3),0)
        XCTAssertEqual(DeckArtLayout.heroOffset(image:art,frame:phone,shape:1920/620),-89.7,accuracy:0.001)
        XCTAssertEqual(DeckArtLayout.heroOffset(image:.zero,frame:phone,shape:1920/620),0)
    }

    func testDeduplicatesAndRecoversWithoutRelaunch() {
        let a=URL(string:"https://example.org/cover")!
        let b=URL(string:"https://example.org/header")!
        let c=URL(fileURLWithPath:"/fixture")
        var f=DeckArtRetry()
        XCTAssertEqual(f.candidates([c,a,b,b,a],now:1),[c,a,b])
        f.failed([a],now:2)
        XCTAssertEqual(f.candidates([a,b,b],now:19),[b])
        XCTAssertEqual(f.candidates([a,b,b],now:22),[a,b])
        f.failed([a,b],now:23)
        XCTAssertTrue(f.candidates([a,b],now:24).isEmpty)
        f.reset()
        XCTAssertEqual(f.candidates([a,b],now:25),[a,b])
    }
}
