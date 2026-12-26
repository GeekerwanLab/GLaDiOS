// SPDX-License-Identifier: GPL-3.0-only
// Local changes, 2026-12-24. BCD 1023, Steam 2358720 and 4115450. Inspect only our own VM metadata.
// No mapping is allocated, dereferenced, changed, released or held by this check.
import Foundation
import Darwin

enum WukongCheck {
    static let m = 1 << 20
    static let floor = 0x119000000, base = 0x140000000, high = 0x180000000
    static let second = base + 128 * m
    static let needed = 708
    static let profilePath = "GameConfigs/5d1b28d82696094f.cfg"
    static let path = "wine/drive_c/Program Files (x86)/Steam/steamapps/common/BlackMythWukong/b1/Binaries/Win64/b1-Win64-Shipping.exe"
    static let end = base + needed * m
    struct Region {
        let lo, hi: Int
        let noAccess: Bool
        let tag: UInt32
        // Only the two BCD reservations (or a coalesced pair) in JITAllocator.c.
        var placeholder: Bool {
            guard noAccess, tag == 0, (lo == base || lo == second), hi > lo else { return false }
            if lo == base && hi == second { return true }
            let extra = hi - second
            return extra >= 256*m && extra <= 1024*m && extra % (16*m) == 0
        }
    }
    enum Status: String { case blocked, tight, room, unknown, skipped }
    struct Result {
        let status: Status
        var lower = 0
        var lowerSkip = 0   // bytes from the window down to the largest run's end
        var upper = 0
        var leadingUpper = 0 // free span directly following the executable
        var secondUpper = 0 // next largest run above this image, in whole MiB
        var followingUpper = 0 // largest run strictly after the leading one
        var followingSkip = 0 // bytes from high down to that run's end
        var held = 0
        // Space already protected immediately after the image, not part of
        // the largest free run. Use it only with explicit pool-split.
        var prefix = 0
        var stackOverlap = false
        var shapes = ""
        var summary: String {
            "fit=\(status.rawValue)\nlowMiB=\(lower)\nhighMiB=\(upper)\nheldMiB=\(held)\nreserves=\(shapes)\n"
        }
        func title(_ name: String, zh: Bool) -> String {
            guard name == "Black Myth: Wukong" || name == "黑神话：悟空" else { return name }
            let label = zh ? "黑神话：悟空" : name
            switch status {
            case .blocked: return zh ? "需重开 GLaDiOS · " + label : "Reopen GLaDiOS · " + label
            case .tight: return zh ? "空间偏紧 · " + label : "Low JIT space · " + label
            case .room: return label + (zh ? " · 空间可用" : " · Space OK")
            default: return name
            }
        }
    }

    // Inputs ordered, non-overlapping. Errors yield no badge. Treat the main stack guard as occupied.
    static func assess(_ regions: [Region], margin: Int = 32, imageMiB: Int = needed) -> Result {
        guard (0...4096).contains(margin), (128...1024).contains(imageMiB) else { return Result(status: .unknown) }
        let end = base + imageMiB*m
        var lead = 0, runnerUp = 0, following = 0, followingSkip = 0
        var cursor = floor, previous = 0, low = 0, lowSkip = 0, top = 0, blocked = false
        var spare = 0, hasMargin = false, reservedEnd = base, stackOverlap = false
        func gap(_ start: Int, _ stop: Int) {
            guard stop > start else { return }
            let below = max(0, min(base, stop) - max(floor, start))
            if below >= 64*m {
                spare = max(spare, below - (hasMargin ? 0 : margin*m))
                if below >= margin*m { hasMargin = true }
            }
            if below > 0 && below >= low {
                low = below
                lowSkip = base - min(base, stop)
            }
            let run = max(0, min(high, stop) - max(end, start))
            if start <= end { lead = run }
            else if run > following {
                following = run
                followingSkip = high - min(high, stop)
            }
            runnerUp = max(runnerUp, min(top, run))
            top = max(top, run)
        }
        // VM entries can be split at object boundaries. Join contiguous anonymous
        // no-access runs first, never across a gap or a stack guard.
        var groups: [Region] = []
        for r in regions {
            guard r.lo >= previous, r.hi > r.lo else { return Result(status: .unknown) }
            previous = r.hi
            if let last = groups.last, last.hi == r.lo, r.lo > base, r.lo < high,
               (last.lo == base || last.lo == second), last.noAccess, r.noAccess, last.tag == 0, r.tag == 0 {
                groups[groups.count-1] = Region(lo: last.lo, hi:r.hi, noAccess: true, tag:0)
            } else { groups.append(r) }
        }
        previous = 0
        for r in groups {
            guard r.lo >= previous, r.hi > r.lo else { return Result(status: .unknown) }
            previous = r.hi
            if r.hi <= floor || r.lo >= high { continue }
            if r.placeholder {
                if r.lo == reservedEnd { reservedEnd = r.hi }
                continue
            }
            if r.lo < end && r.hi > base {
                blocked = true
                if r.tag == VM_MEMORY_STACK { stackOverlap = true }
            }
            gap(cursor, r.lo)
            cursor = max(cursor, r.hi)
        }
        gap(cursor, high)
        // Only count a continuous reservation from the PE image base.
        // The constructor can claim the second run even when an unrelated
        // allocation occupies the first one. A detached tail is unusable.
        let held = min(end, reservedEnd) - base
        // Estimate the fallback for this profile. Classification is advisory only.
        // With page-fit the larger single hole sets A. A below the window rules out C.
        let belowWins = low > top && top < 896*m
        let available = belowWins || spare < 64*m ? 0 : spare
        let status: Status
        if blocked { status = .blocked }
        else if held < 128*m { status = .unknown }
        // Early in SwiftUI launch low may still look like a 624 MiB gap. By the time
        // StikJIT measures it this is often only 144-232 MiB. The upper gap is
        // much more stable. Below the 256 MiB minimum or within one MiB of it,
        // make no promise about the later pool even if the early low gap wins.
        else if top < 257*m { status = .tight }
        else if available == 0 { status = max(low,top) < 336*m ? .tight : .room }
        else if available < 80*m { status = .tight }
        else { status = .room }
        return Result(status: status, lower: low/m, lowerSkip: lowSkip, upper: top/m, leadingUpper: lead/m, secondUpper: runnerUp/m,
                      followingUpper: following/m, followingSkip: followingSkip, held: held/m,
                      prefix: max(0, reservedEnd-end)/m, stackOverlap: stackOverlap)
    }

    static func probe(imageMiB: Int = needed) -> Result {
        guard (128...1024).contains(imageMiB) else { return Result(status: .unknown) }
        let end = base + imageMiB*m
        var ranges: [Region] = []
        var cursor = vm_address_t(floor)
        while cursor < high {
            guard ranges.count < 2048 else { return Result(status: .unknown) }
            var addr = cursor
            var size: vm_size_t = 0
            var depth: natural_t = 0
            var info = vm_region_submap_info_data_64_t()
            var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<Int32>.size)
            let kr = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: Int32.self, capacity: Int(count)) {
                    vm_region_recurse_64(mach_task_self_, &addr, &size, &depth, $0, &count)
                }
            }
            guard kr == KERN_SUCCESS else { return Result(status: .unknown) }
            if addr >= high { break }
            guard info.is_submap == 0 else { return Result(status: .unknown) }
            let (stop, overflow) = addr.addingReportingOverflow(size)
            guard !overflow, stop > cursor, size > 0, stop <= UInt(Int.max) else { return Result(status: .unknown) }
            ranges.append(Region(lo: Int(addr), hi: Int(stop), noAccess: info.protection == VM_PROT_NONE && info.is_submap == 0, tag: info.user_tag))
            cursor = stop
        }
        var result = assess(ranges, imageMiB: imageMiB)
        // Diagnostic counts and rounded lengths only. No absolute addresses or game data.
        result.shapes = ranges.filter { $0.lo < end && $0.hi > base }.prefix(8).map { r in
            let kind = r.lo == base ? "A" : (r.lo == second ? "B" : "X")
            return kind + String((r.hi-r.lo)/m) + (r.noAccess ? "n" : "a") + String(r.tag)
        }.joined(separator: ",")
        return result
    }

    // The Steam game may update independently. Decline to rate a different PE layout.
    static func sameImageLayout(_ head: Data, imageMiB: Int = needed, step: Int = 1) -> Bool {
        guard (128...1024).contains(imageMiB), (1...16).contains(step) else { return false }
        let b = [UInt8](head)
        guard b.count >= 64, b[0] == 0x4d, b[1] == 0x5a else { return false }
        func u32(_ o: Int) -> Int {
            Int(b[o]) | (Int(b[o+1]) << 8) | (Int(b[o+2]) << 16) | (Int(b[o+3]) << 24)
        }
        let pe = u32(60), opt = pe + 24
        guard pe >= 64, opt+160 <= b.count, u32(pe) == 0x4550,
              b[pe+4] == 0x64, b[pe+5] == 0x86, b[pe+22] & 1 == 1,
              u32(pe+20) & 0xffff >= 160, u32(opt+156) == 0,
              b[opt] == 0x0b, b[opt+1] == 0x02, u32(opt+24) == 0x40000000, u32(opt+28) == 1 else { return false }
        let size = u32(opt+56)
        return size > (imageMiB-step)*m && size <= imageMiB*m
    }

    // Snapshot on first UI creation. A later query during a game would see Wine's own mappings.
    static let current: Result = {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return Result(status: .skipped) }
        let cfg = support.appendingPathComponent(profilePath)
        guard let profile = try? FileHandle(forReadingFrom: cfg) else { return Result(status: .skipped) }
        defer { try? profile.close() }
        guard let data = try? profile.read(upToCount: 8193), data.count < 8193,
              let text = String(data: data, encoding: .utf8) else { return Result(status: .skipped) }
        let settings = text.split(whereSeparator: { $0.isNewline }).map { $0.filter { !$0.isWhitespace } }
        guard settings.contains("exe-window-mb=708"), settings.contains("pool-low-margin=32"),
              settings.contains("pool-low=1"), settings.contains("pool-page-fit=1") else { return Result(status: .skipped) }
        let program = docs.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: program.path) else { return Result(status: .skipped) }
        guard let file = try? FileHandle(forReadingFrom: program) else { return Result(status: .skipped) }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 4096), sameImageLayout(head) else { return Result(status: .skipped) }
        return probe()
    }()
}
