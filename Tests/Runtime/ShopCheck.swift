// Opt-in network smoke test. Only anonymous public catalogue requests.
import Foundation
@main enum ShopCheck {
    static func main() async throws {
        let client=DeckShopClient.shared
        let feed=try await client.load(region:"CN")
        for group in DeckShelf.allCases {
            let items=feed[group]
            print(group.title,items.count,items.filter{!$0.images.isEmpty}.count,"with art",items.filter{$0.quote != nil}.count,"with price")
        }
        for text in ["黑神话","影之刃零","Phantom Blade Zero","Portal 2"] {
            let items=try await client.load(term:text,region:"CN")[.hot]
            print(text,items.count,items.first?.id ?? 0,items.first?.title ?? "—",items.first?.images.count ?? 0)
        }
    }
}
