// SPDX-License-Identifier: GPL-3.0-only
// Run with xcrun swift Tools/Localization/ScreenText.swift <controller.py output>.
// Uses on-device Vision and the synthetic simulator fixtures only.
import Foundation
import Vision
import ImageIO

struct Trace: Decodable {
    var viewport: [Int]
    var done: Bool
    struct Step: Decodable { var language: String? }
    var steps: [Step]?
    var english: Bool { steps?.last?.language == "en" }

    // The preview requests portrait or landscapeRight. simctl may return the
    // other pixel layout, even for two captures from the same simulator.
    func orientation(for image: CGImage) -> CGImagePropertyOrientation {
        if viewport[2] > viewport[3], image.width < image.height { return .left }
        if viewport[2] < viewport[3], image.width > image.height { return .right }
        return .up
    }
}

// Vision also recognizes nearly invisible text. Sample linear luminance in
// the two single-line paper fixtures. Trim 2% at each end for stray pixels.
func sampledContrast(_ box:CGRect, in image:CGImage, orientation:CGImagePropertyOrientation) -> Double {
    // Map Vision's oriented bottom-left coordinates back to the raw top-left crop.
    let rect: CGRect
    switch orientation {
    case .left:  rect = CGRect(x:box.minY,y:box.minX,width:box.height,height:box.width)
    case .right: rect = CGRect(x:1-box.maxY,y:1-box.maxX,width:box.height,height:box.width)
    default:     rect = CGRect(x:box.minX,y:1-box.maxY,width:box.width,height:box.height)
    }
    guard let crop=image.cropping(to:VNImageRectForNormalizedRect(rect,image.width,image.height)),
          let gray=CGColorSpace(name:CGColorSpace.linearGray),
          let bitmap=CGContext(data:nil,width:crop.width,height:crop.height,bitsPerComponent:8,
                               bytesPerRow:crop.width,space:gray,bitmapInfo:CGImageAlphaInfo.none.rawValue)
    else {return 0}
    bitmap.draw(crop,in:CGRect(x:0,y:0,width:crop.width,height:crop.height))
    guard let data=bitmap.data else {return 0}
    let pixels=withExtendedLifetime(bitmap) {
        UnsafeBufferPointer(start:data.assumingMemoryBound(to:UInt8.self),count:crop.width*crop.height).sorted()
    }
    let skip=pixels.count/50
    return (Double(pixels[pixels.count-1-skip])+0.05*255)/(Double(pixels[skip])+0.05*255)
}

let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let files=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
    .filter { $0.pathExtension=="png" }
    .sorted { $0.lastPathComponent<$1.lastPathComponent }
var results=[String:[String]]()
let chineseChecks = ["options-paper": ["尚未检"], "options-confirm-paper": ["卸载", "黑神话"]]
let englishChecks = ["options-paper": ["Not checked"], "options-confirm-paper": ["Uninstall", "Black Myth"]]
var failedContrast=false
for file in files {
    try autoreleasepool {
        let key=file.deletingPathExtension().lastPathComponent
        let report=file.deletingPathExtension().appendingPathExtension("json")
        guard FileManager.default.fileExists(atPath:report.path) else {return}
        let trace=try JSONDecoder().decode(Trace.self,from:Data(contentsOf:report))
        guard trace.done,trace.viewport.count==4,let source=CGImageSourceCreateWithURL(file as CFURL,nil),
              let image=CGImageSourceCreateImageAtIndex(source,0,nil) else {return}
        let orientation=trace.orientation(for:image)
        let request=VNRecognizeTextRequest()
        request.recognitionLanguages = trace.english ? ["en-US", "zh-Hans"] : ["zh-Hans", "en-US"]
        request.usesLanguageCorrection=false
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage:image,orientation:orientation).perform([request])
        var observations = request.results ?? []
        // The accurate recognizer sometimes misses a centered status message
        // beneath an icon. Use both passes for English and preserve line order.
        if trace.english {
            let supplemental = VNRecognizeTextRequest()
            supplemental.recognitionLanguages = ["en-US"]
            supplemental.usesLanguageCorrection = false
            supplemental.recognitionLevel = .fast
            try VNImageRequestHandler(cgImage: image, orientation: orientation).perform([supplemental])
            observations += supplemental.results ?? []
        } else if key == "options-quick", orientation == .up,
                  let header = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: image.height * 2 / 5)) {
            // On a compact phone the full-page pass can omit a two-character
            // tab beside the new rows. Read the header again at native scale.
            let tabs = VNRecognizeTextRequest()
            tabs.recognitionLanguages = ["zh-Hans"]
            tabs.usesLanguageCorrection = false
            tabs.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: header, orientation: .up).perform([tabs])
            observations += tabs.results ?? []
        }
        results[key] = observations.compactMap { $0.topCandidates(1).first?.string }
        if let words = (trace.english ? englishChecks : chineseChecks)[key] {
            func matches(_ observation: VNRecognizedTextObservation) -> Bool {
                guard let text=observation.topCandidates(1).first?.string else { return false }
                return words.allSatisfy { text.contains($0) }
            }
            var sample = image
            var row = observations.first(where: matches)
            // Vision can merge the small Chinese status with the chevron or
            // misread its first glyph on a tall phone. Read the value column
            // at native resolution and sample the same pixels Vision saw.
            if row == nil, !trace.english, key == "options-paper", orientation == .up {
                let left = image.width / 2
                let bounds = CGRect(x: left, y: 0, width: image.width - left, height: image.height)
                if let column = image.cropping(to: bounds) {
                    let detail = VNRecognizeTextRequest()
                    detail.recognitionLanguages = ["zh-Hans"]
                    detail.usesLanguageCorrection = false
                    detail.recognitionLevel = .accurate
                    try VNImageRequestHandler(cgImage: column, orientation: .up).perform([detail])
                    if let match = detail.results?.first(where: matches),
                       let text = match.topCandidates(1).first?.string {
                        results[key]?.append(text)
                        sample = column
                        row = match
                    }
                }
            }
            let ratio=row.map { sampledContrast($0.boundingBox,in:sample,orientation:orientation) } ?? 0
            print(key,"sampled contrast",String(format:"%.2f",ratio))
            if ratio<4.5 { failedContrast=true }
        }
    }
}
guard !results.isEmpty else { fatalError("Use controller.py with --screens") }
let encoder=JSONEncoder()
encoder.outputFormatting=[.sortedKeys,.prettyPrinted,.withoutEscapingSlashes]
try encoder.encode(results).write(to:root.appendingPathComponent("snapshot.ocr.json"),options:.atomic)
print("Read \(results.count) snapshots")
if failedContrast {
    print("Missing paper menu label or sampled contrast below 4.5")
    exit(1)
}
