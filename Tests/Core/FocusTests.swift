import XCTest
@testable import DeckCore

final class FocusTests:XCTestCase {
    func testOrderUsesGeometryNotCurrentRing() {
        let f:[String:CGRect]=[
           "s.sound":.init(x:309,y:401,width:724,height:79),
           "s.cpu":.init(x:309,y:254,width:724,height:146),
           "s.download":.init(x:309,y:157,width:724,height:96),
           "s.game":.init(x:309,y:27,width:724,height:131),
           "s.hidden":.zero,"other":.init(x:0,y:99,width:213,height:44)]
        let ids=["s.game","s.download","s.cpu","s.sound"]
        for amount:CGFloat in [0,0.44,112,177.75,-1400.6] {
            XCTAssertEqual(DeckFocusLayout.visualOrder(f.mapValues{$0.offsetBy(dx:0,dy:amount)},prefix:"s."),ids)
        }
        XCTAssertEqual(DeckFocusLayout.unique(ids+ids),ids)
    }
    func testMarginsAndTallRows() {
        let f=DeckFocusLayout.correction
        XCTAssertEqual(f(22,58,0,80,10),0)
        XCTAssertEqual(f(5,58,0,80,10),-5)
        XCTAssertEqual(f(32,75,0,80,10),5)
        XCTAssertEqual(f(-32,135,0,80,10),-42)
        XCTAssertEqual(f(0,0,0,0,10),0)
    }
}
