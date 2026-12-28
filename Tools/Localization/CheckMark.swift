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

    typealias Eye = (x: Double, y: Double, pixels: Int)

    // The welcome steps, buttons and progress now use the same hue as
    // the eye. Keep separate regions separate, then verify the full mark
    // around each possible eye, including the shell and negative space.
    func eyes(reference: Bool) -> [Eye] {
        let width = reference ? w : w / 2, height = reference ? h : h / 3
        var mask = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = offset(x, y)
                if bytes[i] > 230 && (69..<220).contains(bytes[i+1]) && bytes[i+2] < 100 {
                    mask[y * width + x] = true
                }
            }
        }
        var result = [Eye]()
        var stack = [Int]()
        func visit(_ i: Int) {
            guard mask[i] else { return }
            mask[i] = false
            stack.append(i)
        }
        for start in mask.indices where mask[start] {
            var sx = 0, sy = 0, count = 0
            var minX = width, minY = height, maxX = 0, maxY = 0
            visit(start)
            while let i = stack.popLast() {
                let x = i % width, y = i / width
                sx += x
                sy += y
                count += 1
                minX = min(x, minX)
                maxX = max(x, maxX)
                minY = min(y, minY)
                maxY = max(y, maxY)
                if x > 0 { visit(i - 1) }
                if x + 1 < width { visit(i + 1) }
                if y > 0 { visit(i - width) }
                if y + 1 < height { visit(i + width) }
            }
            guard count >= 150 else { continue }
            let ratio = Double(maxX - minX + 1) / Double(maxY - minY + 1)
            // The yellow highlight above the amber region is out of range,
            // leaving a wider-than-tall segment in the approved gradient.
            if (0.75...1.65).contains(ratio) {
                result.append((Double(sx) / Double(count), Double(sy) / Double(count), count))
            }
        }
        return result.sorted { $0.pixels > $1.pixels }
    }

    func matches(_ mark: Raster) -> Bool {
        // brand.py requests portrait. simctl can keep the landscapeRight frame
        // with the UI on its side. Always give an upright mark the first check.
        matchesUpright(mark) || (w > h && Raster(clockwise: self).matchesUpright(mark))
    }

    private func matchesUpright(_ mark: Raster) -> Bool {
        guard let reference = mark.eyes(reference: true).first else { return false }
        return eyes(reference: false).contains { matches(mark, reference: reference, candidate: $0) }
    }

    private func matches(_ mark: Raster, reference a: Eye, candidate b: Eye) -> Bool {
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
              let lens = eyes(reference: true).first, let expected = master.eyes(reference: true).first,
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

    /// Only for the offline, artwork-free fixtures. A large orange play
    /// button or an icon alone must never pass for the launch progress line.
    func checkPalette(_ page: String) -> Bool {
        let stopped = page == "stopped"
        let launching = page == "launch" || stopped
        var navy = 0, white = 0, orange = 0, foreign = 0
        var rows = [Int](repeating: 0, count: h)
        var columns = [Int](repeating: 0, count: w)
        for y in 0..<h {
            for x in 0..<w {
                let i = 4 * (y * w + x)
                let r = Int(bytes[i]), g = Int(bytes[i+1]), b = Int(bytes[i+2])
                if r < 49 && g < 76 && b < 104 && b > r + 10 { navy += 1 }
                if min(r, g, b) > 217 { white += 1 }
                let eye = r > 227 && (108...201).contains(g) && b < 91
                if eye { orange += 1 }
                // Count both axes because some simulators save native orientation.
                if stopped ? (r > 227 && (120...173).contains(g) && (115...168).contains(b)) : eye {
                    rows[y] += 1
                    columns[x] += 1
                }
                if b > 143 && (min(r, b) > g + 29 || (b > g + 60 && b > r + 30)) { foreign += 1 }
            }
        }
        let pixels = w * h
        let light = page == "light"
        let span = max(rows.max() ?? 0, columns.max() ?? 0)
        print("\(page) \(w)×\(h) navy=\(navy) white=\(white) orange=\(orange) indigo/violet=\(foreign) line=\(span)")
        return navy > (light ? pixels / 800 : pixels / 3)
            && white > (light ? pixels / 3 : pixels / 1600)
            // A white options panel beside the navy game view can still
            // leave over one third navy. Reject that frame in dark mode.
            && (page != "dark" || white < pixels / 4)
            && orange > pixels / 4000 && foreign < max(20, pixels / 40_000)
            && (!launching || span > max(w, h) / 6)
    }
}

if CommandLine.arguments.dropFirst().first == "--palette" {
    guard CommandLine.arguments.count == 4,
          ["light", "dark", "launch", "stopped"].contains(CommandLine.arguments[2]) else { exit(2) }
    let frame = try Raster(URL(fileURLWithPath: CommandLine.arguments[3]))
    exit(frame.checkPalette(CommandLine.arguments[2]) ? 0 : 1)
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
