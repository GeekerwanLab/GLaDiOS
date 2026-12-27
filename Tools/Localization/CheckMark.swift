// SPDX-License-Identifier: GPL-3.0-only
// Compare real setup screenshots to the rendered Icon Composer mark. A
// translated title alone cannot detect a missing asset or a stale logo.
import Foundation
import ImageIO
import CoreGraphics

struct Raster {
    let w: Int
    let h: Int
    let bytes: [UInt8]
    private let clockwise: Bool

    init(_ url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
        w = image.width
        h = image.height
        clockwise = false
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileReadTooLarge) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        bytes = Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: 4 * w * h))
    }

    // A clockwise view of the same pixels. Its top left is the raw bottom left.
    private init(clockwise frame: Raster) {
        w = frame.h
        h = frame.w
        bytes = frame.bytes
        clockwise = true
    }

    private func offset(_ x: Int, _ y: Int) -> Int {
        4 * (clockwise ? (w - 1 - x) * h + y : y * w + x)
    }

    // Locate the amber eye. Then independently check the shell, dark field
    // and negative space on a grid. The navigation text is outside the crop.
    func eye(reference: Bool) -> (x: Double, y: Double, pixels: Int)? {
        var sx = 0, sy = 0, count = 0
        for y in 0..<(reference ? h : h / 3) {
            for x in 0..<(reference ? w : w / 2) {
                let i = offset(x, y)
                if bytes[i] > 230 && (69..<220).contains(bytes[i+1]) && bytes[i+2] < 100 {
                    sx += x
                    sy += y
                    count += 1
                }
            }
        }
        guard count >= 150 else { return nil }
        return (Double(sx) / Double(count), Double(sy) / Double(count), count)
    }

    func matches(_ mark: Raster) -> Bool {
        // brand.py requests portrait. simctl can keep the landscapeRight frame
        // with the UI on its side. Always give an upright mark the first check.
        matchesUpright(mark) || (w > h && Raster(clockwise: self).matchesUpright(mark))
    }

    private func matchesUpright(_ mark: Raster) -> Bool {
        guard let a = mark.eye(reference: true), let b = eye(reference: false) else { return false }
        let scale = sqrt(Double(b.pixels) / Double(a.pixels))
        var error = 0, n = 0
        for y in stride(from: 4, to: mark.h, by: 6) {
            for x in stride(from: 4, to: mark.w, by: 6) {
                let i = (y * mark.w + x) * 4
                if mark.bytes[i+3] < 252 { continue }
                let px = Int((b.x + (Double(x) - a.x) * scale).rounded())
                let py = Int((b.y + (Double(y) - a.y) * scale).rounded())
                guard (0..<w).contains(px), (0..<h).contains(py) else { return false }
                let j = offset(px, py)
                for c in 0..<3 {
                    error += abs(Int(mark.bytes[i+c]) - Int(bytes[j+c]))
                    n += 1
                }
            }
        }
        return n > 1000 && Double(error) / Double(n) < 14
    }

    /// The two loose iOS icons are compressed PNGs. Compare their interiors
    /// with the unmasked master, tolerating the OS rim and antialiasing.
    func systemIcon(_ master: Raster, side: Int) -> Bool {
        guard w == side, h == side, master.w == 1024, master.h == 1024,
              let lens = eye(reference: true), let expected = master.eye(reference: true),
              abs(lens.x / Double(w) - expected.x / Double(master.w)) < 0.04,
              abs(lens.y / Double(h) - expected.y / Double(master.h)) < 0.04 else { return false }
        var error = 0, n = 0
        for y in (h / 8)..<(h - h / 8) {
            for x in (w / 8)..<(w - w / 8) {
                let i = (y * w + x) * 4
                let mx = (2 * x + 1) * master.w / (2 * w)
                let my = (2 * y + 1) * master.h / (2 * h)
                let j = (my * master.w + mx) * 4
                for c in 0..<3 {
                    error += abs(Int(bytes[i+c]) - Int(master.bytes[j+c]))
                    n += 1
                }
            }
        }
        return Double(error) / Double(n) < 19
    }
}

if CommandLine.arguments.dropFirst().first == "--system-icons" {
    guard CommandLine.arguments.count == 5 else { exit(2) }
    guard let master = try? Raster(URL(fileURLWithPath: CommandLine.arguments[2])) else {
        print("Invalid GLaDiOS master icon")
        exit(1)
    }
    for (name, side) in zip(CommandLine.arguments.dropFirst(3), [120, 152]) {
        let url = URL(fileURLWithPath: name)
        guard let icon = try? Raster(url), icon.systemIcon(master, side: side) else {
            print("Unexpected GLaDiOS system icon:", url.lastPathComponent)
            exit(1)
        }
    }
    exit(0)
}

let mark = try Raster(URL(fileURLWithPath: CommandLine.arguments[1]))
let root = URL(fileURLWithPath: CommandLine.arguments[2])
let shots = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "png" }
var failures = [String]()
for shot in shots {
    try autoreleasepool {
        if !(try Raster(shot)).matches(mark) { failures.append(shot.lastPathComponent) }
    }
}
guard !shots.isEmpty, failures.isEmpty else {
    print("Missing or unexpected GLaDiOS mark", failures.sorted())
    exit(1)
}
print("GLaDiOS mark verified in \(shots.count) wizard screenshots")
