// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// All links shown in the web sheet are built here. Search, browsing and
/// website checkout are independent of the Windows Steam client's session.
enum DeckSteamLink: Hashable, Sendable, Identifiable {
    case store, cart, wishlist, product(UInt32), search(String)
    var id: Self { self }
    static let host = "store.steampowered.com"
    var url: URL {
        switch self {
        case .store: Self.link("/")
        case .cart: Self.link("/cart/")
        case .wishlist: Self.link("/wishlist/")
        case .product(let app): Self.link("/app/\(app)/")
        case .search(let query): Self.link("/search/",term:query)
        }
    }
    static func link(_ path: String, term: String? = nil, country: String? = nil,
                     language: DeckLanguage = .current) -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = path
        var q: [URLQueryItem] = []
        if let term { q.append(.init(name:"term",value:term)) }
        q.append(.init(name:"l",value:language.storeCode))
        if let country { q.append(.init(name:"cc",value:country)) }
        parts.queryItems = q
        // PHP form-style decoding treats a literal '+' as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        return parts.url!
    }
    static func region(_ code:String?) -> String? {
        guard let code,code.utf8.count==2,code.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
        return code.uppercased()
    }
    static func accepts(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == host && url.user == nil && url.password == nil && url.port == nil
    }
    static func clean(_ value:String,limit:Int=128) -> String {
        let scalars=value.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !(0x202a...0x202e).contains($0.value) &&
            !(0x2066...0x2069).contains($0.value)
        }
        return String(String(scalars).trimmingCharacters(in:.whitespacesAndNewlines).prefix(limit))
    }

    /// Public store capsules use only Valve's secure artwork hosts. Preserve
    /// the opaque version argument, and exclude any paths outside the game.
    static func art(_ text:String?, app:UInt32) -> URL? {
        guard let text,text.utf8.count<=1600,let url=URL(string:text),url.scheme=="https",
              url.user==nil,url.password==nil,url.port==nil,url.fragment==nil,
              let host=url.host,["shared.akamai.steamstatic.com","shared.fastly.steamstatic.com",
                   "shared.cloudflare.steamstatic.com","cdn.akamai.steamstatic.com","cdn.fastly.steamstatic.com",
                   "cdn.cloudflare.steamstatic.com","shared.steamstatic.com","cdn.steamstatic.com"].contains(host),
              !url.path.contains(".."), !url.path.contains("\\"),
              url.path.hasPrefix("/store_item_assets/steam/apps/\(app)/") || url.path.hasPrefix("/steam/apps/\(app)/"),
              ["png","webp","jpeg","jpg","avif"].contains(url.pathExtension.lowercased()) else {return nil}
        return url
    }
}
enum DeckShelf: String, CaseIterable, Sendable, Identifiable {
    case hot="top_sellers", sale="specials", new="new_releases", soon="coming_soon"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hot: deckText("热销", "Top Sellers")
        case .sale: deckText("特惠", "Specials")
        case .new: deckText("新品", "New Releases")
        case .soon: deckText("即将推出", "Coming Soon")
        }
    }
}
struct DeckQuote: Equatable,Sendable {
    let amount:String
    let discount:Int?
    let expires:Date?
    init?(currency:String?,final:Int?,was:Int?,percentage:Int?=nil,ends:Int?=nil,now:Double) {
        guard let currency, currency.utf8.count==3,currency.utf8.allSatisfy({(65...90).contains($0)}),
              let final,(1...100_000_000_000).contains(final) else {return nil}
        if let ends, ends != 0 {
            guard Double(ends) > now else {return nil}
            expires=Date(timeIntervalSince1970:Double(ends))
        } else { expires=nil }
        let prefix = currency == "CNY" ? "¥" : currency == "USD" ? "US$" : currency+" "
        let cents=final % 100
        amount = prefix + String(final/100) + (cents == 0 ? "" : String(format:".%02d",cents))
        // Use only discounts announced by the storefront. Never infer free
        // access, an owned license, or the price of an unreleased game.
        if let was, was>final, let percentage, (1..<100).contains(percentage) {
            discount=percentage
        } else { discount=nil }
    }

    func isExpired(at now:Date) -> Bool {
        guard let expires else { return false }
        return now >= expires
    }
}
struct DeckOffer: Identifiable, Equatable, Sendable {
    let id:UInt32
    let title:String
    let images:[URL]
    fileprivate(set) var quote:DeckQuote?
}
// A transport failure is different from a valid search with zero hits.
// Never surface a raw URL, search query or a web server's response body.
enum DeckShopError: Error, Sendable, Equatable {
    case offline, timeout, dns, disconnected, secure, response, unavailable, tooLarge
    case service(Int)
    static func classify(_ error:Error) -> Self {
        if let issue=error as? Self { return issue }
        let problem = error as NSError
        guard problem.domain == NSURLErrorDomain else { return .unavailable }
        switch URLError.Code(rawValue:problem.code) {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
        case .timedOut: return .timeout
        case .cannotFindHost, .dnsLookupFailed: return .dns
        case .cannotConnectToHost, .networkConnectionLost: return .disconnected
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection: return .secure
        case .cannotParseResponse, .badServerResponse, .cannotDecodeContentData,
             .cannotDecodeRawData, .zeroByteResource: return .response
        default: return .unavailable
        }
    }
    var title:String {
        switch self {
        case .offline: deckText("暂时无法联网", "You’re Offline")
        case .timeout: deckText("连接 Steam 商店超时", "Steam Store Timed Out")
        case .dns: deckText("找不到 Steam 商店服务器", "Steam Store Server Not Found")
        case .disconnected: deckText("与 Steam 商店的连接中断", "Steam Store Connection Lost")
        case .secure: deckText("无法与 Steam 建立安全连接", "Can’t Connect Securely to Steam")
        case .response, .tooLarge: deckText("无法读取 Steam 商店数据", "Can’t Read Steam Store Data")
        case .service(429): deckText("Steam 请求过于频繁", "Too Many Steam Requests")
        case .service(let code): deckText("Steam 商店暂不可用（HTTP \(code)）", "Steam Store Unavailable (HTTP \(code))")
        case .unavailable: deckText("暂时无法载入商店", "Can’t Load the Store")
        }
    }
    var detail:String {
        switch self {
        case .offline: deckText("请检查网络连接和 GLaDiOS 的联网权限，再点「重新载入」。", "Check your connection and GLaDiOS network access, then tap Reload.")
        case .dns: deckText("当前网络无法解析商店地址。请检查网络，或稍后再试。", "This network can’t resolve the store address. Check your connection or try again later.")
        case .secure: deckText("请核对系统日期与时间，并使用可信的网络重试。", "Check the date and time and try again on a trusted network.")
        case .timeout, .disconnected: deckText("当前网络未能完成请求。可重试，也可直接打开 Steam 官网。", "The network couldn’t complete the request. Try again or open the Steam website.")
        case .response: deckText("Steam 返回的内容无法识别。可先在官网查看游戏。", "Steam returned an unexpected response. You can browse games on its website.")
        case .tooLarge: deckText("返回的数据过大。可直接打开官网查看，或稍后再试。", "The response is too large. Open the Steam website or try again later.")
        case .service(429): deckText("请稍等几分钟后重试。", "Wait a few minutes and try again.")
        case .service, .unavailable: deckText("请稍后重新载入，或直接在 Steam 官网上查看。", "Reload later or visit the Steam website.")
        }
    }
}
struct DeckShowcase: Sendable {
    fileprivate static let maxBytes = 2_000_000
    var groups:[DeckShelf:[DeckOffer]]=[:]
    subscript(_ shelf:DeckShelf)->[DeckOffer] {groups[shelf] ?? []}

    // A price can expire before the five-minute page cache. Keep the card and its artwork.
    fileprivate mutating func removeExpiredQuotes(at now:Date) {
        for (shelf,offers) in groups {
            for index in offers.indices where offers[index].quote?.isExpired(at:now) == true {
                groups[shelf]?[index].quote=nil
            }
        }
    }

    static func parse(_ data:Data,search:Bool,now:Double=Date().timeIntervalSince1970) throws -> Self {
        guard data.count <= maxBytes else { throw DeckShopError.tooLarge }
        typealias Map = [String:Any]
        guard let document = try? JSONSerialization.jsonObject(with:data) as? Map else {throw DeckShopError.response}
        var page=Self()
        for shelf in (search ? [.hot] : DeckShelf.allCases) {
            let section=search ? document : document[shelf.rawValue] as? Map
            guard let rows=section?["items"] as? [Any] else { continue }
            var seen=Set<UInt32>(), offers=[DeckOffer]()
            for case let row as Map in rows.prefix(80) {
                guard search ? row["type"] as? String == "app" : row["type"] as? Int == 0,
                      let n=row["id"] as? Int,let app=UInt32(exactly:n),app>0,
                      let value=row["name"] as? String, value.utf8.count<=1024,
                      (row["streamingvideo"] as? Bool) != true else { continue }
                let name=DeckSteamLink.clean(value,limit:160)
                guard !name.isEmpty,seen.insert(app).inserted else { continue }
                var images=[URL]()
                for key in ["header_image","large_capsule_image","tiny_image","small_capsule_image"] {
                    if let image=DeckSteamLink.art(row[key] as? String,app:app),!images.contains(image) { images.append(image) }
                }
                let price=search ? (row["price"] as? Map ?? [:]) : row
                let quote=DeckQuote(currency:price["currency"] as? String,final:price[search ? "final":"final_price"] as? Int,
                                    was:price[search ? "initial":"original_price"] as? Int,
                                    percentage:price["discount_percent"] as? Int,ends:price["discount_expiration"] as? Int,now:now)
                offers.append(DeckOffer(id:app,title:name,images:images,quote:quote))
            }
            page.groups[shelf]=offers
        }
        guard !page.groups.isEmpty,search || page.groups.values.contains(where:{!$0.isEmpty}) else {throw DeckShopError.response}
        return page
    }
}

/// Only constructed when the shop is opened. Never reads account cookies or
/// shares a URL cache with the downloader or sign-in browser.
actor DeckShopClient {
    static let shared = DeckShopClient()
    private let session:URLSession
    private var homeRequest = 0
    private var recent:(region:String?,language:DeckLanguage,expires:Date,page:DeckShowcase,request:Int)?

    // One delegate per task. URLSession's serial delegate queue owns the budget.
    private final class Scope: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let chunks: AsyncThrowingStream<Data, Error>.Continuation
        private var remaining = DeckShowcase.maxBytes

        init(_ chunks: AsyncThrowingStream<Data, Error>.Continuation) { self.chunks = chunks }

        func urlSession(_ session: URLSession,task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url.map(DeckSteamLink.accepts) == true ? request : nil)
        }

        private static func rejection(for response: URLResponse) -> DeckShopError? {
            guard let http = response as? HTTPURLResponse,
                  http.url.map(DeckSteamLink.accepts) == true else { return .unavailable }
            guard http.statusCode == 200 else { return .service(http.statusCode) }
            // Encoded lengths may differ from the decoded bytes delivered below.
            if http.expectedContentLength > DeckShowcase.maxBytes,
               http.value(forHTTPHeaderField: "Content-Encoding") == nil { return .tooLarge }
            return nil
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let error = Self.rejection(for: response) else { return completionHandler(.allow) }
            chunks.finish(throwing: error)
            completionHandler(.cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard data.count <= remaining else {
                chunks.finish(throwing: DeckShopError.tooLarge)
                dataTask.cancel()
                return
            }
            remaining -= data.count
            chunks.yield(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            chunks.finish(throwing: error)
        }
    }
    init(protocolClass: URLProtocol.Type? = nil) {
        let config=URLSessionConfiguration.ephemeral
        if let protocolClass { config.protocolClasses=[protocolClass] }
        config.httpShouldSetCookies=false
        config.httpCookieStorage=nil
        config.urlCredentialStorage=nil
        config.urlCache=nil
        config.timeoutIntervalForRequest=8
        config.timeoutIntervalForResource=13
        session=URLSession(configuration:config)
    }
    deinit { session.invalidateAndCancel() }

    func load(term:String="",region:String?=Locale.current.region?.identifier,refresh:Bool=false,
              language: DeckLanguage = .current, now:@Sendable () -> Date = { .now }) async throws -> DeckShowcase {
        let query=DeckSteamLink.clean(term)
        let cc=DeckSteamLink.region(region)
        if query.isEmpty,!refresh,var recent,recent.region==cc,recent.language==language {
            let date=now()
            if recent.expires > date {
                recent.page.removeExpiredQuotes(at:date)
                self.recent=recent
                return recent.page
            }
        }
        let url=DeckSteamLink.link(query.isEmpty ? "/api/featuredcategories" : "/api/storesearch/",
                                   term:query.isEmpty ? nil : query,country:cc,language:language)
        try Task.checkCancellation()
        if query.isEmpty { homeRequest += 1 }
        let request = homeRequest

        var urlRequest = URLRequest(url: url)
        urlRequest.setValue(language.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        let task = session.dataTask(with: urlRequest)
        let (stream, chunks) = AsyncThrowingStream<Data, Error>.makeStream()
        task.delegate = Scope(chunks)
        chunks.onTermination = { if case .cancelled = $0 { task.cancel() } }
        task.resume()
        var data = Data()
        for try await chunk in stream { data.append(chunk) }
        try Task.checkCancellation()

        let page=try DeckShowcase.parse(data,search:!query.isEmpty,now:now().timeIntervalSince1970)
        try Task.checkCancellation()
        // A later successful refresh may have finished while this request was suspended.
        if query.isEmpty, request > (recent?.request ?? 0) {
            recent=(cc,language,now().addingTimeInterval(300),page,request)
        }
        return page
    }
}
