import XCTest
@testable import DeckCore

final class FXTests: XCTestCase {
    typealias FX = BCDLocalFX
    let panel = FX.Size(2316,1512)
    let desktop = "968x632"

    func testMeasuredPlan() throws {
        let draft = DeckFXDraft([FX.key:"speed"])
        let p = try XCTUnwrap(draft.plan(resolution:desktop,screen:panel).get())
        XCTAssertEqual(p.labels,"772×504 → 1158×756 → 2316×1512")
        XCTAssertEqual(p.gameScale,"67%")
        let tv = try XCTUnwrap(draft.plan(resolution:"1280x720",screen:panel).get())
        XCTAssertLessThan(tv.output.h,panel.h)
        XCTAssertLessThan(abs(tv.output.ratio - 16/9.0),0.002)
    }
    func testSceneRatioComparedToTemporalTarget() throws {
        let draft=DeckFXDraft([FX.key:"speed",FX.source:"ngx"])
        let p=try XCTUnwrap(draft.plan(resolution:desktop,screen:panel).get())
        XCTAssertNil(p.observedPercent(input:776,target:1158))
        XCTAssertNil(p.observedPercent(input:436,target:651))
        XCTAssertEqual(p.observedPercent(input:1158,target:1158),100)
        XCTAssertEqual(p.observedPercent(input:580,target:1158),50)
        XCTAssertNil(p.observedPercent(input:0,target:1158))
        XCTAssertNil(p.observedPercent(input:8400,target:8500))
        XCTAssertTrue(p.shortGuide(wukong:true).contains(DeckLanguage.isChinese ? "清晰度 67%" : "Sampling 67%"))
    }
    func testOneAtomicEditKeepsOtherSettings() throws {
        let previous="# A = on\r\nenv.CLASS = keep=all\r\nflag=1\r\n"
        let text=previous+"bcd-fx-mode=speed\r\n bcd-fx-mode = custom\r\n"
        let found=DeckFXFile.values(text)
        XCTAssertEqual(found[FX.key],"custom")
        var draft=DeckFXDraft(found)
        draft.input="960 × 626";draft.temporal="1，5"
        let p=try XCTUnwrap(draft.plan(resolution:desktop,screen:panel).get())
        XCTAssertEqual(p.labels,"960×626 → 1440×940 → 2316×1512")
        let after=try DeckFXFile.merged(text,expected:found,draft:draft,resolution:desktop,screen:panel)
        XCTAssertTrue(after.hasPrefix(previous))
        XCTAssertEqual(after.components(separatedBy:FX.key).count,2)
        let values=DeckFXFile.values(after)
        XCTAssertEqual(values[FX.input],"960x626")
        XCTAssertEqual(values[FX.temporal],"1.5")
        XCTAssertThrowsError(try DeckFXFile.merged(after,expected:found,draft:draft,resolution:desktop,screen:panel)) {
            XCTAssertEqual($0 as? DeckFXWriteError,.changed)
        }
        draft.mode=""
        let off=try DeckFXFile.merged(after,expected:values,draft:draft,resolution:desktop,screen:panel)
        XCTAssertTrue(off.hasPrefix(previous))
        XCTAssertEqual(DeckFXFile.values(off)[FX.key],"off")
        XCTAssertEqual(DeckFXFile.values(off)[FX.input],"960x626")
    }
    func testFileRoundTripRejectsInvalidTextAndInvalidRatio() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        var draft=DeckFXDraft([FX.key:"custom", FX.input:"960x626",FX.temporal:"1.5",FX.spatial:"1.61"])
        let saved=try DeckFXFile.write(url,expected:[:],draft:draft,resolution:desktop,screen:panel)
        let bytes=try Data(contentsOf:url)
        XCTAssertEqual(DeckFXFile.values(try DeckFXFile.load(url)),saved)
        for invalid in ["1\nfoo=bar","nan","0","2","", "0x02","999999", "1.51"] where !invalid.isEmpty {
            draft.spatial=invalid
            XCTAssertThrowsError(try DeckFXFile.write(url,expected:saved,draft:draft,resolution:desktop,screen:panel))
            XCTAssertEqual(try Data(contentsOf:url),bytes)
        }
        try Data([0xff,0x01]).write(to:url)
        XCTAssertThrowsError(try DeckFXFile.load(url))
    }
    func testPresetsAndPortraitScreen() throws {
        for screen in [panel,FX.Size(1512,2316),FX.Size(2732,2048),FX.Size(3024,1964),FX.Size(2556,1179)] {
            for preset in FX.presets {
                let draft=DeckFXDraft([FX.key:preset.0])
                let p=try XCTUnwrap(draft.plan(resolution:"",screen:screen).get())
                XCTAssertLessThanOrEqual(p.t,2)
                XCTAssertLessThanOrEqual(p.s,2)
                var custom=draft
                custom.customize()
                XCTAssertEqual(try custom.plan(resolution:"",screen:screen).get(),p, "\(screen) \(preset.0)")
            }
        }
    }
}
