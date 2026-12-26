// SPDX-License-Identifier: GPL-3.0-only
// The square fallback uses the approved 1024 px master. Keep its silhouette
// and the link's negative space identical for dark and tinted appearances.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let catalog = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    .appendingPathComponent("AppIcon.appiconset")
let input = URL(fileURLWithPath: CommandLine.arguments[2])
let source = CGImageSourceCreateWithURL(input as CFURL, nil)!
let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
precondition(image.width == 1024 && image.height == 1024 && [CGImageAlphaInfo.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo))
try Data(contentsOf: input).write(to: catalog.appendingPathComponent("AppIcon-1024.png"))

func render(_ name: String, gray: Bool) {
    let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<1024 {
        for x in 0..<1024 {
            let p = data.advanced(by: y * ctx.bytesPerRow + x * 4)
            if gray {
                let v = (54 * Int(p[0]) + 183 * Int(p[1]) + 19 * Int(p[2])) / 256
                for i in 0..<3 { p[i] = UInt8(v) }
            } else {
                // Darken the navy field without changing the white shell or amber eye.
                let factor = 0.63 + 0.37 * min(1, max(0, (Double(p[0]) - 27) / 205))
                for i in 0..<3 { p[i] = UInt8((Double(p[i]) * factor).rounded()) }
            }
        }
    }
    let url = catalog.appendingPathComponent("AppIcon-\(name)-1024.png")
    let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(target, ctx.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(target))
}
render("Dark", gray: false)
render("Tinted", gray: true)
