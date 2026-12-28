// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SafariServices

/// Only a visible system browser handles Steam accounts, cart contents,
/// region changes and payment. It never receives a token from the launcher.
struct DeckSteamWebsite: UIViewControllerRepresentable {
    let destination: DeckSteamLink
    @Environment(\.dismiss) private var dismiss
    class Coordinator: NSObject, SFSafariViewControllerDelegate {
        var done: () -> Void
        init(_ done:@escaping ()->Void) { self.done=done }
        func safariViewControllerDidFinish(_ controller:SFSafariViewController) { done() }
    }
    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }
    func makeUIViewController(context:Context) -> SFSafariViewController {
        let config=SFSafariViewController.Configuration()
        config.barCollapsingEnabled = true
        let vc=SFSafariViewController(url:destination.url,configuration:config)
        vc.delegate=context.coordinator
        vc.dismissButtonStyle = .done
        return vc
    }
    func updateUIViewController(_ controller:SFSafariViewController,context:Context) {}
}

struct DeckShopRow: View {
    enum Format { case feature, compact, standard }
    let game: DeckOffer
    let format: Format
    let owned: Bool
    let coming: Bool
    let key: String
    let show: () -> Void
    @Environment(\.deck) private var metrics
    private var radius:CGFloat { format == .feature ? 21 : 13 }
    var body: some View {
        // Keep the button and its focus registration mounted when a refresh
        // adds or removes a deadline. A single past entry schedules no updates.
        let dates: [Date] = if let expires=game.quote?.expires, expires < .distantFuture {
            // SwiftUI uses the first entry immediately and can skip the final tick.
            [.distantPast,expires,.distantFuture]
        } else {
            [.distantPast]
        }
        return TimelineView(.explicit(dates)) { tick in
            let quote=game.quote
            card(quote?.isExpired(at:max(.now,tick.date)) == true ? nil : quote)
        }
    }
    private func card(_ quote:DeckQuote?) -> some View {
        let label=quote?.amount ?? (coming ? deckText("即将推出", "Coming Soon") : deckText("查看详情", "View Details"))
        let cut=quote?.discount
        let price=priceLabel(label,cut:cut,muted:quote == nil)
        return Button(action:show) {
            Group {
                switch format {
                case .feature:
                    VStack(alignment:.leading,spacing:0) {
                        picture(ratio:2.05)
                        HStack(spacing:10) {
                            Text(verbatim:game.title).font(.title3.bold()).lineLimit(1)
                            Spacer(minLength:0)
                            price
                        }.padding(.horizontal,16).frame(minHeight:54)
                    }.frame(maxHeight:.infinity)
                case .compact:
                    HStack(spacing:metrics.compact ? 9 : 13) {
                        GeometryReader { proxy in
                            art.frame(width:proxy.size.width,height:proxy.size.height)
                        }.frame(width:metrics.width>metrics.height ? min(297,max(92,(metrics.width-2*metrics.margin-metrics.gap)*0.222)) : min(165,max(118,metrics.width * 0.147)))
                        VStack(alignment:.leading,spacing:metrics.compact ? 4 : 7) { heading; price }
                            .padding(.trailing,8).frame(maxWidth:.infinity,alignment:.leading)
                    }
                case .standard:
                    VStack(alignment:.leading,spacing:0) {
                        picture(ratio:2.04)
                        VStack(alignment:.leading,spacing:6) { heading; price }
                            .padding(.horizontal,12).padding(.vertical,10)
                    }
                }
            }
            .background(DeckInk.inset)
            .clipShape(RoundedRectangle(cornerRadius:radius,style:.continuous))
            .overlay { RoundedRectangle(cornerRadius:radius,style:.continuous).strokeBorder(DeckInk.line,lineWidth:0.7) }
            .contentShape(RoundedRectangle(cornerRadius:radius,style:.continuous))
        }.buttonStyle(DeckPress())
        .bcdFocusable(key,cornerRadius:radius,action:show)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(verbatim:[game.title,owned ? deckText("已在游戏库中", "In Library"):nil,cut.map{deckText("优惠百分之\($0)", "\($0)% off")},label].compactMap{$0}.joined(separator:deckText("，", ", "))))
        .accessibilityHint(deckText("在 Steam 商店打开", "Open in Steam Store"))
        .accessibilityIdentifier(key)
    }
    private var heading:some View {
        Text(verbatim:game.title)
            .font(.subheadline.weight(.semibold))
            .lineLimit(format == .compact ? 2 : 1)
            .minimumScaleFactor(0.88).multilineTextAlignment(.leading)
            .frame(maxWidth:.infinity,alignment:.leading)
    }
    private func picture(ratio: CGFloat) -> some View {
        Color.clear.aspectRatio(ratio,contentMode:.fit).overlay { art }
    }
    private var art: some View {
        BCDArtImage(urls:game.images,shape:2.04) {
            DeckSleeve(title:game.title,portrait:false)
        }
        .overlay(alignment:.topLeading) {
            if owned {
                Label(deckText("已入库", "In Library"),systemImage:"checkmark")
                    .font(.caption2.weight(.semibold)).fixedSize()
                    .padding(.horizontal,7).padding(.vertical,4)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.78),in:Capsule()).padding(8)
            }
        }
        .clipped()
    }
    private func priceLabel(_ label:String,cut:Int?,muted:Bool) -> some View {
        HStack(spacing:6) {
            if let cut {
                Text(verbatim:"−\(cut)%")
                    .font(.caption.bold()).monospacedDigit()
                    .foregroundStyle(Color(red:0.10,green:0.19,blue:0.02))
                    .padding(.horizontal,6).padding(.vertical,3)
                    .background(DeckInk.green,in:RoundedRectangle(cornerRadius:5))
            }
            Text(verbatim:label)
                .font(format == .feature ? .headline : .subheadline.weight(.medium))
                .foregroundStyle(muted ? DeckInk.muted : Color.white)
                .lineLimit(1).minimumScaleFactor(0.7)
        }.frame(minHeight:22)
    }
}
