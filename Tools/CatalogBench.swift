// SPDX-License-Identifier: GPL-3.0-only
// swiftc -O Core/DeckCatalog.swift Tools/CatalogBench.swift -o /tmp/ideck-bench
import Foundation

@main struct CatalogBenchmark {
    static let queries = ["影","影之","刃零","b","bla","Phantom Blade","fantasy 21","幻想 22","リ 42","4115450","ＰＨＡＮ","zzz"]
    static func ms(_ s: ContinuousClock.Instant) -> Double {
        let d = s.duration(to:.now).components
        return Double(d.seconds)*1000 + Double(d.attoseconds)*1e-15
    }
    static func main() {
        for count in [552, 4096] {
            var data = (0..<(count-1)).map { i in
                DeckRecord(id:"\(i)", title:"幻想世界 \(i)", aliases:["Fantasy World \(i)", "リバース \(i)", "\(8000000+i)"])
            }
            data.append(.init(id:"4115450",title:"影之刃零",aliases:["Phantom Blade Zero","4115450"]))
            var catalog=DeckCatalog()
            let begin = ContinuousClock.Instant.now
            _ = catalog.update(data)
            let built = ms(begin)
            let filtering = ContinuousClock.Instant.now
            // In the baseline each filter normalizes all titles and aliases during the scan.
            let expected = queries.map { q in
                let pieces = q.split(whereSeparator:\.isWhitespace).map { DeckName.fold(String($0)) }
                return Set(data.filter { row in
                    let keys=([row.title]+row.aliases).map(DeckName.fold)
                    return pieces.allSatisfy { piece in keys.contains { $0.contains(piece) } }
                }.map(\.id))
            }
            let full = ms(filtering)
            var elapsed=[Double]()
            var observed=0
            for _ in 0..<24 {
                let start=ContinuousClock.Instant.now
                let hits = queries.map { catalog.results(.init(text:$0)) }
                elapsed.append(ms(start))
                for (i,rows) in hits.enumerated() {
                    precondition(Set(rows)==expected[i])
                    observed+=rows.count
                }
            }
            elapsed.sort()
            print(String(format:"catalog=%d initial=%.3fms scan=%.3fms indexed-p50=%.3fms indexed-p95=%.3fms batches=24 queries/batch=%d matches=%d",count,built,full,elapsed[12],elapsed[22],queries.count,observed))
        }
    }
}
