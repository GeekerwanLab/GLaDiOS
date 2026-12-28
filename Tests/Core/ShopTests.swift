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
        XCTAssertTrue(DeckShopError.service(429).detail.contains(DeckLanguage.isChinese ? "稍等" : "Wait a few minutes"))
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
        XCTAssertEqual(parts.queryItems?.last?.value,DeckLanguage.current.storeCode)
        XCTAssertFalse(url.absoluteString.contains("+"))
        XCTAssertEqual(DeckSteamLink.product(620).url.absoluteString,"https://store.steampowered.com/app/620/?l=\(DeckLanguage.current.storeCode)")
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
        let quote=try XCTUnwrap(item.quote)
        XCTAssertFalse(quote.isExpired(at:Date(timeIntervalSince1970:119.999)))
        XCTAssertTrue(quote.isExpired(at:Date(timeIntervalSince1970:120)))
        XCTAssertNil(try DeckShowcase.parse(data,search:false,now:120)[.hot].first?.quote)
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
    func testSearchKeepsTheNestedPriceDeadline() throws {
        let data = Data(#"{"items":[{"type":"app","id":1,"name":"A","price":{"currency":"CNY","initial":3500,"final":700,"discount_percent":80,"discount_expiration":120}}]}"#.utf8)
        let result = try DeckShowcase.parse(data, search: true, now: 100)
        let quote = try XCTUnwrap(result[.hot].first?.quote)
        XCTAssertEqual(quote.discount, 80)
        XCTAssertEqual(quote.expires, Date(timeIntervalSince1970: 120))
        XCTAssertNil(try DeckShowcase.parse(data, search: true, now: 120)[.hot].first?.quote)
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

/// Each response is supplied by the test. Never fall through to the network.
private final class ShopStub: URLProtocol, @unchecked Sendable {
    @MainActor static var next: ((ShopStub) -> Void)?
    let stopped = XCTestExpectation(description: "transport stopped")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Task { @MainActor in
            guard let reply = Self.next else {
                XCTFail("Unexpected store request")
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            Self.next = nil
            reply(self)
        }
    }
    override func stopLoading() { stopped.fulfill() }

    func headers(status: Int = 200, length: Int? = nil) {
        // Without a MIME type URLSession can wait for body bytes before delivering headers.
        var fields = ["Content-Type": "application/json"]
        if let length { fields["Content-Length"] = String(length) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
    func send(_ data: Data) { client?.urlProtocol(self, didLoad: data) }
    func finish(_ id: Int, paddedTo size: Int? = nil) {
        let body = Data(#"{"top_sellers":{"items":[{"type":0,"id":\#(id),"name":"本地列表"}]}}"#.utf8)
        headers(length: size ?? body.count)
        send(body)
        if let size { send(Data(repeating: 32, count: size - body.count)) }
        client?.urlProtocolDidFinishLoading(self)
    }

    /// Hold a live request until the test explicitly delivers or cancels it.
    @MainActor static func pending(_ client: DeckShopClient, refresh: Bool = false) async throws
        -> (Task<DeckShowcase, Error>, ShopStub) {
        var request: ShopStub?
        let started = XCTestExpectation(description: "request started")
        next = { request = $0; started.fulfill() }
        let load = Task { try await client.load(region: "CN", refresh: refresh) }
        if await XCTWaiter.fulfillment(of: [started], timeout: 5) != .completed {
            next = nil
            load.cancel()
        }
        return (load, try XCTUnwrap(request))
    }
}

@MainActor
extension ShopTests {
    func testCachedHomeDropsOnlyExpiredQuotesWithoutReloading() async throws {
        let client = DeckShopClient(protocolClass: ShopStub.self)
        let data = Data(#"""
        {"specials":{"items":[
            {"type":0,"id":1,"name":"A","currency":"CNY","original_price":3500,"final_price":700,"discount_percent":80,"discount_expiration":120},
            {"type":0,"id":2,"name":"B","currency":"CNY","original_price":2000,"final_price":1000,"discount_percent":50,"discount_expiration":0},
            {"type":0,"id":3,"name":"C","currency":"CNY","original_price":2000,"final_price":500,"discount_percent":75,"discount_expiration":240}
        ]},"top_sellers":{"items":[{"type":0,"id":4,"name":"D","currency":"CNY","final_price":6800}]}}
        """#.utf8)
        ShopStub.next = { stub in
            stub.headers()
            stub.send(data)
            stub.client?.urlProtocolDidFinishLoading(stub)
        }
        func home(_ seconds: Double) async throws -> DeckShowcase {
            try await client.load(region: "CN", now: { Date(timeIntervalSince1970: seconds) })
        }
        let page = try await home(100)
        XCTAssertEqual(page[.sale].map { $0.quote?.discount }, [80, 50, 75])
        XCTAssertNil(page[.sale].first { $0.id == 2 }?.quote?.expires)
        XCTAssertEqual(page[.hot].first?.quote?.amount, "¥68")
        XCTAssertNil(page[.hot].first?.quote?.expires)
        for now in [119.999, 120, 121, 240, 399.999] {
            let cached = try await home(now)
            let parsed = try DeckShowcase.parse(data, search: false, now: now)
            XCTAssertEqual(cached.groups, parsed.groups)
        }
        ShopStub.next = { $0.finish(5) }
        let renewed = try await home(400)
        XCTAssertEqual(renewed[.hot].first?.id, 5)
    }

    func testSwitchingLanguageInvalidatesFeaturedRequestsButKeepsRegion() async throws {
        let client = DeckShopClient(protocolClass: ShopStub.self)
        for (index, language) in [DeckLanguage.chinese, .english, .chinese].enumerated() {
            ShopStub.next = { stub in
                let components = URLComponents(url: stub.request.url!, resolvingAgainstBaseURL: false)
                let query = components?.queryItems ?? []
                XCTAssertEqual(query.first { $0.name == "cc" }?.value, "JP")
                XCTAssertEqual(query.first { $0.name == "l" }?.value, language == .english ? "english" : "schinese")
                XCTAssertEqual(stub.request.value(forHTTPHeaderField: "Accept-Language"),
                               language == .english ? "en-US,en;q=0.9" : "zh-CN,zh;q=0.9,en;q=0.5")
                stub.finish(index + 1)
            }
            let page = try await client.load(region: "jp", language: language)
            XCTAssertEqual(page[.hot].first?.id, UInt32(index + 1))
            let cached = try await client.load(region: "JP", language: language)
            XCTAssertEqual(cached[.hot].first?.id, page[.hot].first?.id)
        }
    }

    func testShopRegionRefreshAndIndependentSearch() async throws {
        let client = DeckShopClient(protocolClass: ShopStub.self)
        ShopStub.next = { stub in
            XCTAssertEqual(stub.request.url, DeckSteamLink.link("/api/featuredcategories", country: "CN"))
            XCTAssertEqual(stub.request.value(forHTTPHeaderField: "Accept-Language"), DeckLanguage.current.acceptLanguage)
            stub.finish(1, paddedTo: 2_000_000)
        }
        let page = try await client.load(region: "cn")
        XCTAssertEqual(page[.hot].first?.title, "本地列表")
        let cached = try await client.load(region: "CN")
        XCTAssertEqual(cached[.hot].first?.id, 1)

        ShopStub.next = { $0.finish(2) }
        let refreshed = try await client.load(region: "CN", refresh: true)
        XCTAssertEqual(refreshed[.hot].first?.id, 2)
        for id in [10, 11] {
            ShopStub.next = { stub in
                XCTAssertEqual(stub.request.url, DeckSteamLink.link("/api/storesearch/", term: "测试 +", country: "US"))
                stub.headers()
                stub.send(Data(#"{"items":[{"type":"app","id":\#(id),"name":"结果"}]}"#.utf8))
                stub.client?.urlProtocolDidFinishLoading(stub)
            }
            let results = try await client.load(term: "  测试 + ", region: "us")
            XCTAssertEqual(results[.hot].first?.id, UInt32(id))
        }
        let home = try await client.load(region: "cn")
        XCTAssertEqual(home[.hot].first?.id, 2)
        ShopStub.next = { stub in
            XCTAssertEqual(stub.request.url, DeckSteamLink.link("/api/featuredcategories", country: "US"))
            stub.finish(3)
        }
        let other = try await client.load(region: "us")
        XCTAssertEqual(other[.hot].first?.id, 3)
    }

    func testSlowHomeCannotReplaceNewerRefresh() async throws {
        let client = DeckShopClient(protocolClass: ShopStub.self)
        let (slow, request) = try await ShopStub.pending(client)
        defer { slow.cancel() }
        ShopStub.next = { $0.finish(2) }
        let fresh = try await client.load(region: "CN", refresh: true)
        request.finish(1)
        let first = try await slow.value
        let cached = try await client.load(region: "CN")
        XCTAssertEqual(first[.hot].first?.id, 1)
        XCTAssertEqual(fresh[.hot].first?.id, 2)
        XCTAssertEqual(cached[.hot].first?.id, 2)
    }

    func testCancelledRefreshLeavesCacheIntact() async throws {
        let client = DeckShopClient(protocolClass: ShopStub.self)
        ShopStub.next = { $0.finish(1) }
        _ = try await client.load(region: "CN")
        let (load, request) = try await ShopStub.pending(client, refresh: true)
        request.headers()
        request.send(Data("{}".utf8))
        load.cancel()
        do { _ = try await load.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled) }
        let stopped = await XCTWaiter.fulfillment(of: [request.stopped], timeout: 5)
        XCTAssertEqual(stopped, .completed)
        let cached = try await client.load(region: "CN")
        XCTAssertEqual(cached[.hot].first?.id, 1)
    }

    func testShopStopsOversizedRepliesBeforeEndOfBody() async throws {
        for (status, length, expected): (Int, Int?, DeckShopError) in [
            (200, 2_000_001, .tooLarge), (200, nil, .tooLarge), (429, 2_000_001, .service(429))
        ] {
            let client = DeckShopClient(protocolClass: ShopStub.self)
            let (load, request) = try await ShopStub.pending(client)
            request.headers(status: status, length: length)
            if length == nil {
                request.send(Data(repeating: 32, count: 2_000_000))
                request.send(Data([32]))
            }
            // No EOF. A client that buffers the entire reply will never finish.
            let stopped = await XCTWaiter.fulfillment(of: [request.stopped], timeout: 5)
            guard stopped == .completed else {
                load.cancel()
                XCTFail("Transport did not stop for \(expected)")
                continue
            }
            do { _ = try await load.value; XCTFail("Expected \(expected)") }
            catch { XCTAssertEqual(error as? DeckShopError, expected) }
        }
    }
}
