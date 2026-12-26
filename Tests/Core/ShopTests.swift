import XCTest
@testable import DeckCore
final class ShopTests: XCTestCase {
    func testStoreFailureHasNoPrivateInfo() {
        for (code,expected):(URLError.Code,DeckShopError) in [(.timedOut,.timeout),(.notConnectedToInternet,.offline),
                (.cannotFindHost,.dns),(.secureConnectionFailed,.secure),(.dataNotAllowed,.offline),
                (.networkConnectionLost,.disconnected),(.cannotDecodeRawData,.response)] {
            let error=NSError(domain:NSURLErrorDomain,code:code.rawValue,userInfo:[NSLocalizedDescriptionKey:"secret search"])
            let issue=DeckShopError.classify(error)
            XCTAssertEqual(issue,expected)
            XCTAssertFalse((issue.title+issue.detail).contains("secret"))
        }
        XCTAssertTrue(DeckShopError.service(503).title.contains("503"))
        XCTAssertTrue(DeckShopError.service(429).detail.contains("稍等"))
    }
    func testInvalidReplyIsNotEmptySearch() throws {
        XCTAssertThrowsError(try DeckShowcase.parse(Data("<html>redirect</html>".utf8),search:true)) {
            XCTAssertEqual(DeckShopError.classify($0),.response)
        }
        XCTAssertTrue(try DeckShowcase.parse(Data(#"{"items":[]}"#.utf8),search:true)[.hot].isEmpty)
    }
    func testCanonicalLinks() throws {
        let q="影之刃零 + VR&test=1? /#"
        let url=DeckSteamLink.search(q).url
        let parts=try XCTUnwrap(URLComponents(url:url,resolvingAgainstBaseURL:false))
        XCTAssertEqual(parts.queryItems?.first?.value,q)
        XCTAssertEqual(parts.queryItems?.last?.value,"schinese")
        XCTAssertFalse(url.absoluteString.contains("+"))
        XCTAssertEqual(DeckSteamLink.product(620).url.absoluteString,"https://store.steampowered.com/app/620/?l=schinese")
        XCTAssertTrue(DeckSteamLink.accepts(DeckSteamLink.cart.url))
        XCTAssertNil(DeckSteamLink.region("apple"))
        XCTAssertEqual(DeckSteamLink.region("cn"),"CN")
        XCTAssertEqual(DeckSteamLink.clean("  名称\u{202e}A\n "),"名称A")
    }
    func testOffer() throws {
        let data=Data(#"{"top_sellers":{"items":[{"id":620,"type":0,"name":"  Portal 2 ","currency":"CNY","original_price":3500,"final_price":700,"discount_percent":80,"discount_expiration":120,"header_image":"https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/620/header.jpg?t=2"},{"id":620,"type":0,"name":"duplicate"},{"id":620,"type":1,"name":"sub"},{"id":0,"name":"bad","type":0},{"type":0,"id":7},null]}}"#.utf8)
        let feed=try DeckShowcase.parse(data,search:false,now:100)
        let item=try XCTUnwrap(feed[.hot].first)
        XCTAssertEqual(feed[.hot].count,1)
        XCTAssertEqual(item.title,"Portal 2")
        XCTAssertEqual(item.quote?.amount,"¥7")
        XCTAssertEqual(item.quote?.discount,80)
        XCTAssertEqual(item.images.count,1)
        XCTAssertNil(try DeckShowcase.parse(data,search:false,now:121)[.hot].first?.quote)
    }
    func testMissingPriceAndSearch() throws {
        let data=Data(#"{"items":[{"id":4115450,"name":"影之刃零","type":"app","price":{"currency":"CNY","final":3980}},{"id":1,"type":"app","name":"新品"},{"id":2,"type":"bundle","name":"其他"}]}"#.utf8)
        let items=try DeckShowcase.parse(data,search:true)[.hot]
        XCTAssertEqual(items.map(\.title),["影之刃零","新品"])
        XCTAssertEqual(items.first?.quote?.amount,"¥39.80")
        XCTAssertNil(items.last?.quote)
        XCTAssertNil(DeckQuote(currency:"CNY",final:0,was:nil,now:0))
        XCTAssertEqual(try DeckShowcase.parse(Data(#"{"items":[]}"#.utf8),search:true)[.hot].count,0)
        XCTAssertThrowsError(try DeckShowcase.parse(data,search:false))
        XCTAssertThrowsError(try DeckShowcase.parse(Data(repeating:0,count:2_000_001),search:true))
    }
    func testCapsuleSources() {
        let path="/store_item_assets/steam/apps/620/header_schinese.jpg"
        let host="https://shared.fastly.steamstatic.com"
        XCTAssertNotNil(DeckSteamLink.art(host+path,app:620))
        for u in [host+".example.org"+path,host+":8080"+path,"http://shared.akamai.steamstatic.com"+path,host+path+"/../abc.png",host+path+".html","file://"+path] {
            XCTAssertNil(DeckSteamLink.art(u,app:620))
        }
        XCTAssertNil(DeckSteamLink.art(host+path,app:1))
    }
}
