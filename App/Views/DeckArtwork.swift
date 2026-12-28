// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Shared by the library, details and launch screens while the game has no art.
/// Keep the left and bottom clear for the title, progress and controls.
struct DeckHeroPlaceholder: View {
    var body: some View {
        GeometryReader { area in
            let width = area.size.width
            let height = area.size.height
            let wide = width > height
            let diameter = min(width * 0.36, height * 0.72)
            ZStack {
                DeckInk.backdrop
                ZStack {
                    Circle().stroke(DeckInk.shell.opacity(0.08), lineWidth: 1)
                        .frame(width: diameter * 1.58, height: diameter * 1.58)
                    Circle().trim(from: 0.03, to: 0.44)
                        .stroke(DeckInk.shell.opacity(0.15), lineWidth: diameter * 0.065)
                        .frame(width: diameter, height: diameter)
                    Circle().trim(from: 0.46, to: 0.99)
                        .stroke(DeckInk.shell.opacity(0.24), lineWidth: diameter * 0.065)
                        .frame(width: diameter, height: diameter)
                    Circle().stroke(DeckInk.shell.opacity(0.14), lineWidth: 1)
                        .frame(width: diameter * 0.70, height: diameter * 0.70)
                    Circle().fill(DeckInk.action)
                        .frame(width: diameter * 0.23, height: diameter * 0.23)
                        .shadow(color: DeckInk.ember.opacity(0.5), radius: diameter * 0.14)
                }
                .frame(width: diameter, height: diameter)
                .rotationEffect(.degrees(-32))
                .position(x: width * (wide ? 0.76 : 0.67), y: height * (wide ? 0.44 : 0.29))
            }.clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A library capsule with no image yet. No animation, game-specific palettes,
/// extra network lookups or per-tile timers while a library is on screen.
struct DeckSleeve: View {
    let title: String
    var portrait = true
    var desktop = false

    var body: some View {
        GeometryReader { area in
            let short = max(0, min(area.size.width, area.size.height))
            let side = min(short * 0.40, 64)
            ZStack {
                LinearGradient(stops:[
                    .init(color:DeckInk.inset,location:0),
                    .init(color:DeckInk.top,location:0.58),
                    .init(color:DeckInk.panel,location:1)
                ],startPoint:.topLeading,endPoint:.bottomTrailing)
                if desktop {
                    VStack(spacing:short*0.10) {
                        Path { p in
                            let edge = side * 0.475
                            for col in 0...1 {
                                for row in 0...1 {
                                    p.addRect(CGRect(x:CGFloat(col)*(side-edge),y:CGFloat(row)*(side-edge),width:edge,height:edge))
                                }
                            }
                        }.fill(DeckInk.active).frame(width:side,height:side)
                        if short > 75 { label(short) }
                    }
                } else if !title.isEmpty {
                    label(short)
                }
            }
            .frame(width:area.size.width,height:area.size.height)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
    private func label(_ unit: CGFloat) -> some View {
        Text(verbatim:title)
            .font(.system(size:min(portrait ? 24 : 22,max(10,unit*(portrait ? 0.131 : 0.24))),weight:.semibold))
            .foregroundStyle(DeckInk.shell)
            .lineLimit(portrait ? 4 : 2).minimumScaleFactor(0.62).allowsTightening(true)
            .multilineTextAlignment(.center)
            .padding(.horizontal,unit * 0.098)
    }
}

/// Build once from an already decoded image. The frame keeps only this tiny
/// diffuse thumbnail in addition to the readable landscape capsule.
enum DeckLetterbox {
    static func make(_ image: UIImage) -> UIImage? {
        guard let data=image.cgImage,
              let ctx=CGContext(data:nil,width:7,height:5,bitsPerComponent:8,bytesPerRow:32,
                                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
              else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(data,in:CGRect(x:0,y:0,width:7,height:5))
        return ctx.makeImage().map { UIImage(cgImage:$0) }
    }
}
