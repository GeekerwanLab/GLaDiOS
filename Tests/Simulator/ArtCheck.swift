// SPDX-License-Identifier: GPL-3.0-only
#if IDECK_PREVIEW
import Foundation
import UIKit

@MainActor enum DeckArtCheck {
    enum Issue: Error { case input, fallback, initial, revalidate, crop, purge }

    static func run() async {
        let root = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
        let result = root.appendingPathComponent("ArtCheck.txt")
        func write(_ s:String) { try? Data(s.utf8).write(to:result,options:.atomic) }
        let temp=root.appendingPathComponent(UUID().uuidString)
        write("running")
        do {
            try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
            defer {try? FileManager.default.removeItem(at:temp)}
            func sample(_ name:String)throws -> URL {
                guard let u=Bundle.main.url(forResource:name,withExtension:"jpg",subdirectory:"PreviewArt/2358720") else {throw Issue.input}
                return u
            }
            let primary=temp.appendingPathComponent("pending.jpg")
            let source=try sample("library_600x900")
            let urls=[primary,try sample("header")]
            let shape:CGFloat=2.0/3.0
            let size=CGSize(width:192,height:288)
            func load() async -> UIImage? {
                await BCDArt.shared.load(urls,pixels:size,fit:.fill,glow:false,shape:shape)?.image
            }
            guard let initial=await load(),initial.size.width>initial.size.height,initial.size.width<=208 else { throw Issue.fallback }
            try FileManager.default.copyItem(at:source,to:primary)
            guard let interim=await load(),interim === initial else { throw Issue.initial }
            write("interim \(initial.size.width)×\(initial.size.height)")
            try await Task.sleep(for:.seconds(DeckArtRetry.delay + 0.3))
            guard let final=await load(),final !== initial else { throw Issue.revalidate }
            guard final.size.width>=192,final.size.height>final.size.width else {throw Issue.crop}
            BCDArt.shared.purge()
            guard BCDArt.shared.cached(urls,glow:false) == nil else {throw Issue.purge}
            write("PASS fallback \(initial.size.width)×\(initial.size.height), preferred \(final.size.width)×\(final.size.height), purge")
        } catch {write("FAIL \(error)")}
    }
}
#endif
