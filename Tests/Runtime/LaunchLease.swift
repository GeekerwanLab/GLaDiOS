// SPDX-License-Identifier: GPL-3.0-only
// Exercise the actual no-access mappings at arbitrary host addresses.
// Never request executable pages, move a native allocation, or start a game.
import Darwin
import Foundation

@main enum LaunchLeaseTest {
    static let m = WukongCheck.m
    typealias Region = WukongCheck.Region

    static func geometry() {
        let v = WukongCheck.base
        let first = Region(lo: v, hi: v + 128*m, noAccess: true, tag: 0)
        let tail = Region(lo: first.hi, hi: v + 752*m, noAccess: true, tag: 0)
        let obstacle = Region(lo: v - 152*m, hi: v - 144*m, noAccess: false, tag: 2)
        let stack = Region(lo: v + 756*m, hi: v + 765*m, noAccess: false, tag: UInt32(VM_MEMORY_STACK))
        let state = WukongCheck.assess([obstacle,first,tail,stack])
        precondition(state.held == 708 && state.prefix == 44)
        precondition(state.lower == 472 && state.lowerSkip == 152*m && state.upper == 259)
        let guardPage = Region(lo: v + 700*m, hi: v + 703*m, noAccess: true, tag: UInt32(VM_MEMORY_STACK))
        let busy = WukongCheck.assess([first,guardPage])
        precondition(busy.status == .blocked && busy.stackOverlap)
        let outside = WukongCheck.assess([first,tail,stack])
        precondition(!outside.stackOverlap && outside.lowerSkip == 0 && outside.lower == 624)
        // A trailing placeholder alone previously reported 580 MiB held.
        let detached = WukongCheck.assess([tail,stack])
        precondition(detached.status == .unknown && detached.held == 0 && detached.prefix == 0)
        let occupied = Region(lo: v + 93*m, hi: first.hi, noAccess: false, tag: 2)
        let missingHead = WukongCheck.assess([occupied,tail,stack])
        precondition(missingHead.status == .blocked && missingHead.held == 0 && missingHead.prefix == 0)
        let small = Region(lo: first.hi, hi: v + 704*m, noAccess: true, tag: 0)
        precondition(WukongCheck.assess([first,small]).held == 704)
        // One stack overlaps Wukong's 708 MiB but leaves PBZ's 480 MiB clear.
        let narrow = Region(lo: first.hi, hi: v + 688*m, noAccess: true, tag: 0)
        let mini = WukongCheck.assess([first,narrow,guardPage], imageMiB: 480)
        precondition(!mini.stackOverlap && mini.held == 480 && mini.leadingUpper == 220)
        precondition(mini.upper == 321 && mini.secondUpper == 220)
        precondition(mini.followingUpper == 321 && mini.followingSkip == 0)
        let highMapping = Region(lo: v + 983*m, hi: v + 985*m, noAccess: false, tag: 2)
        let offset = WukongCheck.assess([first,narrow,guardPage,highMapping], imageMiB:480)
        precondition(offset.followingUpper == 280 && offset.followingSkip == 41*m)
        let both = WukongCheck.assess([first,tail,stack], imageMiB: 480)
        precondition(both.held == 480 && both.leadingUpper == 276 && both.secondUpper == 259)
        precondition(WukongCheck.assess([first,tail,stack], imageMiB: Int.max).status == .unknown)
        // A valid 128 MiB prefix can still leave the end of the image blocked.
        for offsetMiB in [189, 253] {
            let address = v + offsetMiB * m
            let heap = Region(lo: address, hi: address + 16384, noAccess: false, tag: 1)
            let conflict = WukongCheck.assess([first, heap], imageMiB: 352)
            precondition(conflict.status == .blocked && conflict.held == 128 && !conflict.stackOverlap)
        }
        // Two other launches only obtained the upper placeholder. One live
        // heap page in the first 128 MiB prevents this fixed image.
        for offsetMiB in [61, 93] {
            let address = v + offsetMiB * m
            let earlyHeap = Region(lo: address, hi: address + 16384, noAccess: false, tag: 1)
            let earlyConflict = WukongCheck.assess([earlyHeap, tail, stack], imageMiB: 352)
            precondition(earlyConflict.status == .blocked && earlyConflict.held == 0 && !earlyConflict.stackOverlap)
        }
        let edge = Region(lo: v + 352*m, hi: v + 352*m + 16384, noAccess: false, tag: 1)
        precondition(WukongCheck.assess([first, edge], imageMiB: 352).status != .blocked)
        precondition(WukongCheck.assess([first,narrow,guardPage], imageMiB: 352).held == 352)
    }

    static func defaults() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent(WukongCheck.path)
        try FileManager.default.createDirectory(at:app.deletingLastPathComponent(), withIntermediateDirectories:true)
        let test = { DeckSpaceLease.canUseDefaults(documents:dir, support:dir) }
        precondition(!test())
        var data = Data(repeating: 0, count: 4096)
        func put(_ offset: Int, _ bytes: [UInt8]) {
            data.replaceSubrange(offset..<offset+bytes.count, with: bytes)
        }
        put(0,[0x4d,0x5a]); put(60,[128]); put(128,[0x50,0x45,0,0,0x64,0x86])
        put(148,[240,0,0x23,0]); put(152,[0x0b,2]); put(176,[0,0,0,0x40,1])
        put(208,[0,0,0x3d,0x2c]) // 707.8125 MiB
        try data.write(to:app)
        precondition(test())
        let launch = dir.appendingPathComponent(DeckSpaceLease.phantomPath)
        try FileManager.default.createDirectory(at:launch.deletingLastPathComponent(), withIntermediateDirectories:true)
        try data.write(to:launch)
        precondition(DeckSpaceLease.phantomState(documents:dir, support:dir) == nil)
        var pbz = data
        pbz.replaceSubrange(208..<212, with: [0, 0xb0, 0x40, 0x1d]) // 468 MiB plus 44 KiB
        try pbz.write(to:launch)
        precondition(DeckSpaceLease.phantomState(documents:dir, support:dir) != nil)
        pbz.replaceSubrange(208..<212, with: [0, 0, 0, 0x1d])
        precondition(!WukongCheck.sameImageLayout(pbz,imageMiB:480,step:16))
        let sb = dir.appendingPathComponent(DeckSpaceLease.stellarBladePath)
        func checkSB(_ status: WukongCheck.Status) -> String {
            DeckSpaceLease.stellarBladeSummary(documents: dir) { size in
                precondition(size == 352)
                return WukongCheck.Result(status: status)
            }
        }
        precondition(checkSB(.blocked).isEmpty)
        try FileManager.default.createDirectory(at: sb.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: sb)
        precondition(checkSB(.blocked).isEmpty)
        var retail = data
        retail.replaceSubrange(208..<212, with: [0, 0x30, 0xfa, 0x15])
        try retail.write(to: sb)
        precondition(checkSB(.blocked) == "sbWindowMiB=352\nsbFit=blocked\nsbStack=false\n")
        precondition(checkSB(.tight) == "sbWindowMiB=352\nsbFit=clear\n")
        precondition(checkSB(.unknown).isEmpty)
        retail[150] = 0x22
        try retail.write(to: sb)
        precondition(checkSB(.blocked).isEmpty)
        let config = dir.appendingPathComponent("bcd.cfg")
        try Data("pool = 896".utf8).write(to: config)
        precondition(DeckSpaceLease.phantomState(documents:dir,support:dir) == nil)
        precondition(!test())
        try Data("vsync = 0".utf8).write(to: config)
        precondition(test())
        let profile = dir.appendingPathComponent(WukongCheck.profilePath)
        try FileManager.default.createDirectory(at:profile.deletingLastPathComponent(), withIntermediateDirectories:true)
        try Data("pool-low = 0".utf8).write(to:profile)
        precondition(!test())
        try Data("# pool-low = 0\nbcd-fx-mode = speed".utf8).write(to:profile)
        precondition(test())
        let auto = DeckSpaceLease(state:.init(status:.blocked),size:592,automatic:true)
        auto.arm()
        let request = { (id:Int, text:String?) in DeckPoolLayout.settings(text,steamID:id,active:profile,global:config) }
        precondition(request(2358720,nil) == DeckPoolLayout.baseConfig)
        let resolution = "metalfx-upscale = 1.3"
        precondition(request(2358720,resolution)?.hasPrefix(resolution+"\n") == true)
        precondition(request(4115450,resolution) == resolution)
        precondition(request(1044620,nil) == nil)
        for text in ["pool = 280","exe-window-mb = 512","pool-page-fit = 0","\u{FEFF}pool-split = 0","env.BCD_WK_EARLY_MIB = 0"] {
            precondition(request(2358720,text) == text)
        }
        try Data("pool-pair = 0".utf8).write(to:profile)
        precondition(request(2358720,nil) == nil)
        try Data(repeating:0x61,count:65537).write(to:profile)
        precondition(request(2358720,nil) == nil)
        try Data("# no override".utf8).write(to:profile)
        precondition(!DeckPoolLayout.handBack().split)
        precondition(request(2358720,nil) == nil)
        for i in [0,60,128,132,148,150,152,179,180,211,308] {
            var other = data; other[i] ^= i == 148 ? 0x80 : 1
            precondition(!WukongCheck.sameImageLayout(other))
        }
        for n in [0,63,64,150,293,311] { precondition(!WukongCheck.sameImageLayout(Data(data.prefix(n)))) }
    }

    static func mac() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let contents = dir.appendingPathComponent(DeckSpaceLease.davePath)
        let manager = FileManager.default
        func fixture(_ path: String, _ size: UInt64) throws {
            let url = contents.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.truncate(atOffset: size)
        }
        let blank = { DeckSpaceLease(state: .init(status: .skipped), size: 0) }
        blank().includeDave(documents: dir) { fatalError("absent game") }
        try fixture("MacOS/DAVE THE DIVER", 118_432)
        try fixture("Frameworks/GameAssembly.dylib", 742_816_560)
        try fixture("Frameworks/UnityPlayer.dylib", 60_922_079)
        blank().includeDave(documents: dir) { fatalError("different build") }
        let player = contents.appendingPathComponent("Frameworks/UnityPlayer.dylib")
        let other = contents.appendingPathComponent("other")
        try fixture("other", 60_922_080)
        try manager.removeItem(at: player)
        try manager.createSymbolicLink(at: player, withDestinationURL: other)
        precondition(!DeckSpaceLease.daveInstalled(dir))
        try manager.removeItem(at: player)
        try manager.moveItem(at: other, to: player)
        precondition(DeckSpaceLease.daveInstalled(dir))

        guard let arena = mmap(nil, 1700*m, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0),
              arena != MAP_FAILED else { fatalError("no Mac test arena") }
        let start = Int(bitPattern: arena), base = start + 640*m, high = base + 1024*m
        func hole(_ lo: Int, _ n: Int) {
            precondition(munmap(UnsafeMutableRawPointer(bitPattern: lo), n*m) == 0)
        }
        hole(base - 624*m, 472)
        hole(base + 128*m, 416)
        hole(high - 448*m, 448)
        defer {
            hole(start, 16)
            hole(base - 152*m, 280)
            hole(base + 544*m, 32)
            hole(high, 36)
        }
        func check(_ state: WukongCheck.Result, at top: Int?, pending: Bool = false) {
            let lease = blank()
            if pending {
                lease.includePhantom(.init(status: .blocked), base: base)
                lease.includeDave(documents: dir, base: base) { fatalError("PBZ recheck first") }
                lease.arm()
                lease.recheckPhantom(base: base) { .init(status: .blocked) }
            }
            lease.includeDave(documents: dir, base: base) { state }
            lease.includeDave(documents: dir, base: base) { fatalError("more than one probe") }
            lease.arm()
            if let top {
                precondition(lease.summary.contains("macUnityStagedMiB=416\n"))
                precondition(EarlySpace(384, top: top).amount == 0)
                let flags = DeckPoolLayout.handBack()
                precondition(!flags.split && !flags.phantomLargeTail && !lease.giveBack())
                precondition(EarlySpace(384, top: top).amount == 416)
            } else {
                precondition(!lease.summary.contains("macUnityStagedMiB=416\n"))
                precondition(lease.giveBack())
            }
            lease.includeDave(documents: dir, base: base) { fatalError("already returned") }
        }
        let low = base - 152*m
        check(.init(status: .blocked, lower: 472, lowerSkip: 152*m), at: low, pending: true)
        check(.init(status: .tight, lower: 472, lowerSkip: 152*m, prefix: 336), at: low)
        check(.init(status: .room, lower: 472, lowerSkip: 152*m, prefix: 416), at: nil)
        check(.init(status: .skipped, lower: 472, lowerSkip: 152*m), at: nil)
        check(.init(status: .unknown, lower: 472, lowerSkip: Int.max), at: nil)
        check(.init(status: .tight, leadingUpper: 386, followingUpper: 269), at: nil)
        check(.init(status: .room, leadingUpper: 416), at: base + 544*m)
        let blocker = EarlySpace.exact(4, top: low)
        precondition(blocker.amount == 4)
        check(.init(status: .blocked, lower: 472, lowerSkip: 152*m), at: nil)
        check(.init(status: .blocked, lower: 472, lowerSkip: 152*m,
                    followingUpper: 432, followingSkip: 16*m), at: high - 16*m)
        precondition(EarlySpace.exact(4, top: low).amount == 0)
        precondition(blocker.release())
        let shared = blank()
        shared.includePhantom(.init(status: .room, lower: 472, lowerSkip: 152*m, upper: 448, held: 480), base: base)
        precondition(shared.summary.contains("pbzStagedMiB=472"))
        shared.includeDave(documents: dir, base: base) { fatalError("unnecessary second lease") }
        precondition(shared.giveBack())
        print("Mac Unity launch staging, identity, PBZ sharing, handoff and fallback passed")
    }

    static func hotPursuit(base: Int, high: Int, headFree: Bool = false) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let image = dir.appendingPathComponent(DeckSpaceLease.pursuitPath)
        let profile = dir.appendingPathComponent(DeckSpaceLease.pursuitProfile)
        let global = dir.appendingPathComponent("bcd.cfg")
        let make = { DeckSpaceLease(state: .init(status: .skipped), size: 0, base: base, high: high) }
        func ignore(_ lease: DeckSpaceLease) {
            lease.includeHotPursuit(documents: dir, support: dir, base: base) { fatalError("unexpected probe") }
        }
        ignore(make())
        try fm.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: profile.deletingLastPathComponent(), withIntermediateDirectories: true)
        var pe = Data(repeating: 0, count: 4096)
        func put(_ offset: Int, _ bytes: [UInt8]) {
            pe.replaceSubrange(offset..<offset+bytes.count, with: bytes)
        }
        put(0, [0x4d,0x5a]); put(60, [128]); put(128, [0x50,0x45,0,0,0x64,0x86])
        put(148, [240,0,0x23,0]); put(152, [0x0b,2]); put(176, [0,0,0,0x40,1])
        put(208, [0,0,0,0x1d]) // 464 MiB belongs to another layout.
        try pe.write(to: image)
        ignore(make())
        put(208, [0,0,0xb4,0x1b])
        try pe.write(to: image)
        for file in [global, profile] {
            try Data("pool = 512".utf8).write(to: file)
            ignore(make())
            try fm.removeItem(at: file)
        }
        let low = base - 152*m
        var state = WukongCheck.Result(status: .room, lower: 472, lowerSkip: 152*m,
            upper: 280, leadingUpper: 272, followingUpper: 280, held: 448, prefix: 272)
        func check(_ value: WukongCheck.Result, lower: Int, upper: Int) {
            let lease = make()
            lease.includeHotPursuit(documents: dir, support: dir, base: base) { value }
            ignore(lease)
            lease.arm()
            if lower > 0 {
                precondition(lease.summary.contains("hprStagedMiB=\(lower)\nhprUpperMiB=\(upper)\n"))
                precondition(EarlySpace(416, top: low).amount == 0)
                if upper > 0 { precondition(EarlySpace.exact(176, top: high).amount == 0) }
                let flags = DeckPoolLayout.handBack()
                precondition(!flags.split && !flags.phantomLargeTail && !lease.giveBack())
            } else {
                precondition(!lease.summary.contains("hprStagedMiB=") && lease.giveBack())
            }
            ignore(lease)
            precondition(EarlySpace(416, top: low).amount == 448)
            precondition(EarlySpace.exact(176, top: high).amount == 176)
        }
        // Test the same early and main-queue calls as the device. The first
        // 128 MiB are occupied during the first test pass and free on the next.
        func retry(_ later: WukongCheck.Result, _ result: WukongCheck.Result? = nil) {
            let hold = make()
            hold.includeHotPursuit(documents: dir, support: dir, base: base) { .init(status: .blocked) }
            hold.arm()
            var probes = [later] + (result.map { [$0] } ?? [])
            hold.includeHotPursuit(documents: dir, support: dir, base: base) { probes.removeFirst() }
            ignore(hold)
            let success = result?.held == 448 && result?.status == .room
            precondition(probes.isEmpty && hold.summary.contains("hprInitialFit=blocked"))
            precondition(hold.summary.contains("hprRecoveredMiB=128") == success)
            precondition(hold.summary.contains("hprStagedMiB=448") == success)
            precondition(EarlySpace.exact(4, top: base + 128*m).amount == (headFree && !success ? 4 : 0))
            precondition(!DeckPoolLayout.handBack().phantomLargeTail && !hold.giveBack())
            precondition(EarlySpace.exact(4, top: base + 128*m).amount == (headFree ? 4 : 0))
            precondition(EarlySpace(416, top: low).amount == 448)
        }
        retry(.init(status: .blocked))
        if headFree {
            retry(.init(status: .unknown), .init(status: .room, held: 128))
            retry(.init(status: .unknown), state)
            return
        }
        retry(.init(status: .unknown))
        let late = make()
        late.includeHotPursuit(documents: dir, support: dir, base: base) { .init(status: .blocked) }
        late.arm()
        precondition(!DeckPoolLayout.handBack().split && !late.giveBack())
        ignore(late)
        check(.init(status: .blocked, stackOverlap: true), lower: 0, upper: 0)
        check(state, lower: 448, upper: 280)
        let saved = "pool-split=1\npool-above-window = 1\npool-page-fit=1\npool-low=1\npool-low-margin = 32\n"
        for bad in ["pool-low=1", saved + "pool-low-margin=16", saved + "exe-window-mb=448",
                    saved + "env.MADEIRA_NO_EXE_WINDOW=1", saved + String(repeating: " ", count: 65536)] {
            try Data(bad.utf8).write(to: profile)
            ignore(make())
        }
        try Data((saved + "pool-split-retry=1").utf8).write(to: profile)
        try Data(saved.utf8).write(to: global)
        ignore(make())
        try fm.removeItem(at: global)
        check(state, lower: 448, upper: 280)
        try fm.removeItem(at: profile)
        state.followingUpper = 200
        check(state, lower: 448, upper: 176)
        state.followingSkip = Int.max
        check(state, lower: 448, upper: 0)
        state.held = 432
        check(state, lower: 0, upper: 0)
        state.held = 448
        check(.init(status: .blocked, lower: 472, lowerSkip: 152*m, held: 448), lower: 0, upper: 0)
        state.lowerSkip = Int.max
        check(state, lower: 0, upper: 0)
        let shared = make()
        shared.includePhantom(.init(status: .room, lower: 472, lowerSkip: 152*m, upper: 448, held: 480), base: base)
        ignore(shared)
        precondition(shared.giveBack())
        print("Hot Pursuit image, settings, reservation and handoff passed")
    }

    static func main() {
        geometry()
        try! defaults()
        try! mac()
        let bytes = 1700*m
        guard let arena = mmap(nil, bytes, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0),
              arena != MAP_FAILED else { fatalError("no test arena") }
        let start = Int(bitPattern: arena)
        let base = start + 640*m, high = base + 1024*m
        // Only return the selected holes to the OS. Every other page remains
        // occupied so a mistaken request cannot accidentally fit.
        func hole(_ lo: Int, _ n: Int) {
            precondition(munmap(UnsafeMutableRawPointer(bitPattern:lo), n*m) == 0)
        }
        hole(base-624*m, 472)
        hole(base+704*m,4)
        hole(high-280*m,280)
        try! hotPursuit(base: base, high: high)
        let layout = WukongCheck.Result(status: .room, lower: 472, lowerSkip: 152*m,
                                         upper: 259, held: 708, prefix: 44)
        let lease = DeckSpaceLease(state: layout, size: 592, base: base, high: high)
        var phantom = layout
        phantom.held = 480
        phantom.leadingUpper = 272
        phantom.upper = 272
        phantom.secondUpper = 252
        lease.includePhantom(phantom, base: base)
        precondition(lease.summary.contains("pbzStagedMiB=472"))
        precondition(lease.split && lease.amount == 472)
        lease.arm()
        lease.arm()
        precondition(EarlySpace.exact(252, top: high).amount == 0)
        precondition(EarlySpace(416, top: base-152*m).amount == 0)
        precondition(DeckPoolLayout.handBack().split)
        precondition(!DeckPoolLayout.handBack().split)
        precondition(!lease.giveBack())
        let restored = EarlySpace(416, top: base-152*m)
        precondition(restored.amount == 448)
        precondition(!lease.giveBack())
        precondition(EarlySpace(416, top: base-152*m).amount == 0)
        precondition(restored.release())

        let alone = DeckSpaceLease(state: .init(status: .skipped), size: 0, base: base, high: high)
        alone.includePhantom(phantom, base: base)
        precondition(alone.summary.contains("pbzStagedMiB=472") && alone.amount == 0)
        alone.arm()
        precondition(EarlySpace(416, top: base-152*m).amount == 0)
        precondition(!DeckPoolLayout.handBack().split && !alone.giveBack())
        precondition(EarlySpace(416, top: base-152*m).amount == 448)
        var short = layout
        short.held = 704
        short.prefix = 0
        short.upper = 291
        let end = base + 708*m
        let occupied = EarlySpace.exact(4, top: end)
        precondition(occupied.amount == 4)
        let miss = DeckSpaceLease(state: short, size: 592, base: base, high: high)
        precondition(miss.amount == 0 && !miss.split && miss.summary.contains("afterWindowMiB=704"))
        precondition(EarlySpace.exact(4, top: end).amount == 0)
        precondition(occupied.release())
        let repaired = DeckSpaceLease(state: short, size: 592, base: base, high: high)
        precondition(repaired.amount == 472 && !repaired.split && repaired.summary.contains("afterWindowMiB=708"))
        precondition(EarlySpace.exact(4, top: end).amount == 0)
        repaired.arm()
        precondition(!DeckPoolLayout.handBack().split) // other titles also get back the single run
        precondition(EarlySpace.exact(280, top: high).amount == 280)
        precondition(EarlySpace.exact(4, top: end).amount == 4)
        short = WukongCheck.Result(status: .blocked, lower: 472, upper: 290, held: 704)
        precondition(DeckSpaceLease(state: short, size: 592, base: base, high: high).amount == 0)
        let conflict = EarlySpace.exact(252, top: high)
        precondition(conflict.amount == 252)
        let denied = DeckSpaceLease(state: layout, size: 592, base: base, high: high)
        precondition(denied.amount == 0)
        precondition(EarlySpace(416, top: base-152*m).amount == 448)
        precondition(conflict.release())
        // A 240 + 280 map is useful for both titles. In PBZ alone the new
        // suffix lease must also work away from the shared region's edge.
        let alternate = WukongCheck.Result(status:.room, lower:472, lowerSkip:152*m,
            upper:280, leadingUpper:240, secondUpper:240, followingUpper:280,
            held:480, prefix:240)
        let shared = DeckSpaceLease(state: .init(status:.room, lower:472, lowerSkip:152*m, upper:280, held:708),
                                    size:592, base:base, high:high)
        shared.includePhantom(alternate, base:base)
        precondition(shared.amount == 472 && shared.summary.contains("pbzPairTailMiB=272"))
        shared.arm()
        let returned = DeckPoolLayout.handBack()
        precondition(!returned.split && returned.phantomLargeTail)
        precondition(!DeckPoolLayout.handBack().phantomLargeTail)
        precondition(EarlySpace.exact(280, top:high).amount == 280)
        // PBZ 269 + 272, with Wukong already holding the last 252.
        let narrow = WukongCheck.Result(status:.room, lower:472, lowerSkip:152*m, upper:272,
            leadingUpper:269, secondUpper:269, followingUpper:272, held:480, prefix:256)
        let topUp = DeckSpaceLease(state:layout, size:592, base:base, high:high)
        topUp.includePhantom(narrow, base:base)
        precondition(topUp.split && topUp.summary.contains("upperHoldMiB=252\n"))
        precondition(topUp.summary.contains("pbzTailExtensionMiB=20\n") && topUp.summary.contains("pbzPairTailMiB=272\n"))
        precondition(EarlySpace.exact(20, top:high-252*m).amount == 0)
        precondition(EarlySpace.exact(252, top:high).amount == 0)
        topUp.arm()
        let both = DeckPoolLayout.handBack()
        precondition(both.split && both.phantomLargeTail && !topUp.giveBack())
        precondition(EarlySpace.exact(272, top:high).amount == 272)
        // A late third-party claim on the prefix must survive the handoff.
        let foreign = EarlySpace.exact(4, top:high-260*m)
        precondition(foreign.amount == 4)
        let blockedPrefix = DeckSpaceLease(state:layout, size:592, base:base, high:high)
        blockedPrefix.includePhantom(narrow, base:base)
        precondition(blockedPrefix.split && !blockedPrefix.summary.contains("pbzPairTailMiB"))
        blockedPrefix.arm()
        let wukongOnly = DeckPoolLayout.handBack()
        precondition(wukongOnly.split && !wukongOnly.phantomLargeTail)
        precondition(EarlySpace.exact(252, top:high).amount == 252)
        precondition(EarlySpace.exact(4, top:high-260*m).amount == 0 && foreign.release())
        precondition(EarlySpace.exact(272, top:high).amount == 272)
        var shifted = alternate
        shifted.followingSkip = 8*m
        shifted.followingUpper = 272
        shifted.upper = 272
        let extra = DeckSpaceLease(state:.init(status:.skipped), size:0, base:base, high:high)
        extra.includePhantom(shifted, base:base)
        precondition(extra.summary.contains("pbzPairTailMiB=272"))
        extra.arm()
        precondition(EarlySpace.exact(272, top:high-8*m).amount == 0)
        precondition(DeckPoolLayout.handBack().phantomLargeTail)
        let occupiedTail = EarlySpace.exact(272, top:high-8*m)
        precondition(occupiedTail.amount == 272)
        let missTail = DeckSpaceLease(state:.init(status:.skipped), size:0, base:base, high:high)
        missTail.includePhantom(shifted, base:base)
        missTail.arm()
        precondition(!missTail.summary.contains("pbzPairTailMiB") && !DeckPoolLayout.handBack().phantomLargeTail)
        precondition(EarlySpace.exact(272, top:high-8*m).amount == 0 && occupiedTail.release())
        precondition(EarlySpace.exact(280, top:high).amount == 280)
        precondition(EarlySpace(416, top:base-152*m).amount == 448)
        // A good first run still uses the original 272 + 176 orientation.
        phantom.prefix = 272
        phantom.followingUpper = 252
        let regular = DeckSpaceLease(state:.init(status:.skipped), size:0, base:base, high:high)
        regular.includePhantom(phantom, base:base)
        regular.arm()
        precondition(regular.summary.contains("pbzPairTailMiB=176"))
        precondition(EarlySpace.exact(176, top:high).amount == 0)
        precondition(!DeckPoolLayout.handBack().phantomLargeTail)
        precondition(EarlySpace.exact(280, top:high).amount == 280)
        // Test the three short constructor results from cold launches. Only
        // release the missing part of the mock PE range as the test advances.
        func pending(_ held: Int, stack: Bool = false) -> DeckSpaceLease {
            let holder = DeckSpaceLease(state: .init(status:.skipped), size:0, base:base, high:high)
            holder.includePhantom(.init(status:.blocked, held:held, stackOverlap:stack), base:base)
            holder.arm()
            return holder
        }
        func after(_ held: Int) -> WukongCheck.Result {
            var state = alternate
            state.held = min(480,held)
            state.prefix = max(0, held-480)
            return state
        }
        let stack = pending(128, stack:true)
        stack.recheckPhantom(base:base) { fatalError("never retry a stack collision") }
        precondition(stack.summary.contains("pbzStack=true"))
        let persistent = pending(128)
        persistent.recheckPhantom(base:base) { .init(status:.blocked, held:128) }
        precondition(persistent.summary.contains("pbzRecheckFit=blocked") && persistent.summary.contains("pbzFit=blocked"))
        precondition(!DeckPoolLayout.handBack().phantomLargeTail)
        let race = pending(464)
        race.recheckPhantom(base:base) { after(464) }
        precondition(race.summary.contains("pbzFit=blocked")) // original owner still present
        precondition(!DeckPoolLayout.handBack().phantomLargeTail)
        var previous = 704
        for held in [464,128,0] {
            hole(base + held*m, previous - held)
            previous = held
            let retry = pending(held)
            var probes: [WukongCheck.Result] = held == 0
                ? [.init(status:.unknown), after(128), after(656)]
                : [after(held), after(656)]
            retry.recheckPhantom(base:base) { probes.removeFirst() }
            retry.recheckPhantom(base:base) { fatalError("second retry") }
            precondition(probes.isEmpty && retry.summary.contains("pbzRecoveredMiB=\(656-held)\n"))
            precondition(retry.summary.contains("pbzHeldMiB=480\n") && retry.summary.contains("pbzPairTailMiB=272"))
            precondition(EarlySpace.exact(4, top:base+656*m).amount == 0)
            precondition(EarlySpace.exact(4, top:base+128*m).amount == 0)
            precondition(DeckPoolLayout.handBack().phantomLargeTail)
            precondition(EarlySpace.exact(4, top:base+656*m).amount == 4)
            precondition(EarlySpace.exact(4, top:base+128*m).amount == (held == 0 ? 4 : 0))
        }
        let incomplete = pending(0)
        var rollback: [WukongCheck.Result] = [.init(status:.unknown), after(128), .init(status:.blocked)]
        incomplete.recheckPhantom(base:base) { rollback.removeFirst() }
        precondition(rollback.isEmpty && incomplete.summary.contains("pbzFit=blocked"))
        precondition(EarlySpace.exact(4, top:base+656*m).amount == 4)
        precondition(EarlySpace.exact(4, top:base+128*m).amount == 4)
        precondition(!DeckPoolLayout.handBack().phantomLargeTail)
        let late = pending(0)
        precondition(!DeckPoolLayout.handBack().phantomLargeTail)
        late.recheckPhantom(base:base) { fatalError("must not probe after handoff") }
        precondition(late.summary.contains("pbzFit=blocked"))
        try! hotPursuit(base: base, high: high, headFree: true)
        // Only the pieces originally retained by this test.
        hole(start,16)
        hole(base-152*m,152)
        hole(end,36)
        hole(high,36)
        print("Launch reservation, hole choice, conflicting owners, handoff and rollback passed")
    }
}
