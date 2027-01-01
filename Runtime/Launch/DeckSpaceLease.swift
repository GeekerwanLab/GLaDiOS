// SPDX-License-Identifier: GPL-3.0-only
// GLaDiOS 2026-12-22. The framework sees the game before library layout.
// Keep only the no-access mappings we obtained until the first pool census.
import Foundation

final class DeckSpaceLease: @unchecked Sendable {
    private let tail, upper, lower: EarlySpace
    private let lock = NSLock()
    private var observer: NSObjectProtocol?
    private var returned = false
    private let automatic: Bool
    let requested: Int
    let amount: Int
    let split: Bool
    private(set) var summary: String
    private var fallback: EarlySpace?
    private var phantomUpper: EarlySpace?
    private var phantomLargeTail = false
    private var pending: WukongCheck.Result?
    private var recoveredHead, recoveredRun: EarlySpace?
    private var macChecked = false
    private var macSpace: EarlySpace?
    private var pursuitChecked = false
    private var pursuitPending = false
    private var pursuitUpper: EarlySpace?

    static let pursuitPath = "wine/drive_c/Program Files (x86)/Steam/steamapps/common/Need For Speed Hot Pursuit Remastered/NFS11Remastered.exe"
    static let pursuitProfile = "GameConfigs/b3a7bd580817303e.cfg"

    // With a 448 MiB image the main thread can split the remaining 576 MiB.
    // While the library loads, keep room below it for FEX and preserve the
    // unclaimed run above the stack. The debugger measures both again at Play.
    func includeHotPursuit(documents: URL, support: URL, base: Int = WukongCheck.base,
                           probe: () -> WukongCheck.Result = { WukongCheck.probe(imageMiB: 448) }) {
        lock.lock()
        defer { lock.unlock() }
        guard !returned, !pursuitChecked || pursuitPending, pending == nil else { return }
        let retry = pursuitPending
        pursuitPending = false
        pursuitChecked = true
        let image = documents.appendingPathComponent(Self.pursuitPath)
        guard amount == 0, fallback == nil, macSpace == nil, recoveredRun == nil, recoveredHead == nil,
              let info = try? FileManager.default.attributesOfItem(atPath: image.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let file = try? FileHandle(forReadingFrom: image) else { return }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 4096),
              WukongCheck.sameImageLayout(header, imageMiB: 448, step: 16),
              DeckPoolLayout.permitsDefaults(documents.appendingPathComponent("bcd.cfg")),
              DeckPoolLayout.permitsHotPursuit(support.appendingPathComponent(Self.pursuitProfile)) else { return }
        var state = probe()
        let m = WukongCheck.m
        // A temporary mapping can prevent the constructor from claiming its
        // first 128 MiB while the second part is still in place. Recheck once
        // on the main queue, before layout, without disturbing any owner.
        if !retry, state.status == .blocked, !state.stackOverlap, state.held == 0 {
            pursuitPending = true
            summary += "hprInitialFit=blocked\nhprInitialReserves=\(state.shapes)\n"
            return
        }
        var head: EarlySpace?
        if retry {
            summary += "hprRecheckFit=\(state.status.rawValue)\nhprRecheckReserves=\(state.shapes)\n"
            if state.status == .unknown, !state.stackOverlap, state.held == 0,
               (624*m...(Int.max - 1024*m)).contains(base),
               let area = EarlySpace.phantomExtension(from: 0, through: 128, base: base) {
                head = area
                state = probe()
            }
        }
        summary += "hprFit=\(state.status.rawValue)\nhprHeldMiB=\(state.held)\nhprLowerMiB=\(state.lower)\n"
        summary += "hprLeadMiB=\(state.leadingUpper)\nhprFollowingMiB=\(state.followingUpper)\n"
        guard state.status == .room || state.status == .tight, state.held == 448, !state.stackOverlap,
              (624*m...(Int.max - 1024*m)).contains(base), (224...624).contains(state.lower),
              (0...((624 - state.lower)*m)).contains(state.lowerSkip) else { return }
        let lead = state.leadingUpper, next = state.followingUpper
        let low = EarlySpace.below(416, available: state.lower, top: base - state.lowerSkip)
        guard low.amount > 0 else { return }
        if let head {
            recoveredHead = head
            summary += "hprRecoveredMiB=\(head.amount)\n"
        }
        fallback = low
        if (128...400).contains(lead), (128...lead).contains(state.prefix),
           (176...(576 - lead)).contains(next),
           (0...((576 - lead - next)*m)).contains(state.followingSkip) {
            let top = base + 1024*m - state.followingSkip
            pursuitUpper = next >= 224 ? EarlySpace.below(416, available: next, top: top)
                                      : EarlySpace.exact(176, top: top)
        }
        summary += "hprStagedMiB=\(low.amount)\nhprUpperMiB=\(pursuitUpper?.amount ?? 0)\n"
    }

    // This is only a startup hint for DAVE build 27054572 in the default
    // library. Launch still verifies every image, the depot and the license.
    static let davePath = "wine/drive_c/Program Files (x86)/Steam/steamapps/common/Dave the Diver/DaveTheDiver.app/Contents"
    static func daveInstalled(_ documents: URL) -> Bool {
        let contents = documents.appendingPathComponent(davePath)
        for (path, bytes) in [("MacOS/DAVE THE DIVER", 118_432),
                              ("Frameworks/GameAssembly.dylib", 742_816_560),
                              ("Frameworks/UnityPlayer.dylib", 60_922_080)] {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: contents.appendingPathComponent(path).path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? NSNumber)?.intValue == bytes else { return false }
        }
        return true
    }

    // This Unity export needs one 414 MiB run. Library layout can consume
    // the lower gap when a startup allocation blocked the constructor's
    // placeholder. Preserve free space only until the ordinary pool census.
    // Let PBZ finish its one pending measurement before taking any space.
    func includeDave(documents: URL, base: Int = WukongCheck.base, probe: () -> WukongCheck.Result = {
        WukongCheck.probe(imageMiB: 128)
    }) {
        lock.lock()
        defer { lock.unlock() }
        guard !returned, !macChecked, pending == nil, !pursuitPending else { return }
        macChecked = true
        guard max(amount, fallback?.amount ?? 0) < 414, Self.daveInstalled(documents) else { return }
        let state = probe()
        let m = WukongCheck.m, size = 416
        guard state.status != .skipped, (0..<414).contains(state.prefix),
              (624*m...(Int.max - 1024*m)).contains(base) else { return }
        // EarlySpace's 384 MiB hint includes a 32 MiB margin. No MAP_FIXED,
        // retries at smaller sizes or changes to an existing mapping.
        var tops = [Int]()
        if (size...624).contains(state.lower), (0...((624 - state.lower)*m)).contains(state.lowerSkip) {
            tops.append(base - state.lowerSkip)
        }
        if (size...896).contains(state.followingUpper),
           (0...((896 - state.followingUpper)*m)).contains(state.followingSkip) {
            tops.append(base + 1024*m - state.followingSkip)
        }
        if (size...896).contains(state.leadingUpper), state.leadingUpper - state.prefix >= size {
            tops.append(base + (128 + state.leadingUpper)*m)
        }
        for top in tops {
            let candidate = EarlySpace(384, top: top)
            if candidate.amount == size, candidate.end == top {
                macSpace = candidate
                break
            }
        }
        summary += "macUnityEarlyMiB=\(state.prefix)\nmacUnityLowerMiB=\(state.lower)\n"
            + "macUnityNextMiB=\(state.followingUpper)\nmacUnityStagedMiB=\(macSpace?.amount ?? 0)\n"
    }

    // Check the fixed child, not the small Steam launcher. Read the map
    // before any title claims extra space. No allocation or pool estimate.
    static let stellarBladePath = "wine/drive_c/Program Files (x86)/Steam/steamapps/common/StellarBlade/SB/Binaries/Win64/SB-Win64-Shipping.exe"

    static func stellarBladeSummary(documents: URL,
                                    probe: (Int) -> WukongCheck.Result = { WukongCheck.probe(imageMiB: $0) }) -> String {
        let size = DeckPoolLayout.stellarBladeWindow
        let url = documents.appendingPathComponent(stellarBladePath)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let file = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 4096),
              WukongCheck.sameImageLayout(header, imageMiB: size) else { return "" }
        let state = probe(size)
        switch state.status {
        case .blocked: return "sbWindowMiB=\(size)\nsbFit=blocked\nsbStack=\(state.stackOverlap)\n"
        case .room, .tight: return "sbWindowMiB=\(size)\nsbFit=clear\n"
        case .skipped, .unknown: return ""
        }
    }

    // Steam's default PBZ entry is a folder. Its launcher can relocate, but
    // the actual 64-bit image needs a distinct fixed window, rounded to 16 MiB.
    static let phantomPath = "wine/drive_c/Program Files (x86)/Steam/steamapps/common/PBZ/platform/steam/PBZ.exe"
    static let phantomProfile = "GameConfigs/7b3de8e67afb1127.cfg"

    static func phantomState(documents: URL, support: URL) -> WukongCheck.Result? {
        guard let file = try? FileHandle(forReadingFrom: documents.appendingPathComponent(phantomPath)) else { return nil }
        defer { try? file.close() }
        let size = DeckPoolLayout.phantomWindow
        guard let header = try? file.read(upToCount: 4096),
              WukongCheck.sameImageLayout(header, imageMiB: size, step: 16),
              DeckPoolLayout.permitsDefaults(documents.appendingPathComponent("bcd.cfg")),
              DeckPoolLayout.permitsDefaults(support.appendingPathComponent(phantomProfile)) else { return nil }
        return WukongCheck.probe(imageMiB: size)
    }

    // Measure both images before reserving any ranges. Share the same lower
    // run. Never mistake the other title's upper hold for an obstruction.
    func includePhantom(_ state: WukongCheck.Result?, base: Int = WukongCheck.base) {
        guard let state, pending == nil, fallback == nil, phantomUpper == nil, !returned, observer == nil else { return }
        if state.status == .blocked, !state.stackOverlap, amount == 0, tail.amount == 0 {
            // One more census on the first main queue turn. The launcher's
            // starting receipt has no final PBZ verdict while this is pending.
            pending = state
            summary += "pbzInitialHeldMiB=\(state.held)\npbzInitialReserves=\(state.shapes)\n"
            return
        }
        stagePhantom(state, base: base)
    }

    // The constructor might have lost a race with a temporary startup mapping.
    // Never move or unmap it. Only acquire free pages, then require a fresh
    // census of the full image and lead before staging the lower and upper runs.
    func recheckPhantom(base: Int = WukongCheck.base, probe: () -> WukongCheck.Result = {
        WukongCheck.probe(imageMiB: DeckPoolLayout.phantomWindow)
    }) {
        lock.lock()
        defer { lock.unlock() }
        guard let initial = pending else { return }
        pending = nil
        var verdict = initial
        defer { stagePhantom(verdict, base: base) }
        guard !returned else { return }
        var state = probe()
        summary += "pbzRecheckFit=\(state.status.rawValue)\npbzRecheckReserves=\(state.shapes)\n"
        guard state.status != .blocked else { return }
        var head, run: EarlySpace?
        if state.held == 0 {
            // A detached second constructor mapping only counts after the
            // missing 128 MiB head has really been claimed and remeasured.
            head = EarlySpace.phantomExtension(from: 0, through: 128, base: base)
            guard head != nil else { return }
            state = probe()
        }
        guard state.status == .room || state.status == .tight, state.held >= 128,
              let second = DeckPoolLayout.phantomTail(lead: state.leadingUpper, following: state.followingUpper)
        else { return }
        let target = DeckPoolLayout.phantomWindow + DeckPoolLayout.phantomMain - second
        let have = state.held + state.prefix
        if have < target {
            run = EarlySpace.phantomExtension(from: have, through: target, base: base)
            guard run != nil else { return }
            state = probe()
        }
        guard state.status == .room || state.status == .tight,
              state.held == DeckPoolLayout.phantomWindow, state.held + state.prefix >= target,
              DeckPoolLayout.phantomTail(lead: state.leadingUpper, following: state.followingUpper) == second
        else { return }
        recoveredHead = head
        recoveredRun = run
        verdict = state
        summary += "pbzRecoveredMiB=\((head?.amount ?? 0) + (run?.amount ?? 0))\n"
    }

    private func stagePhantom(_ state: WukongCheck.Result, base: Int) {
        summary += "pbzFit=\(state.status.rawValue)\npbzHeldMiB=\(state.held)\npbzStack=\(state.stackOverlap)\n"
        guard state.status == .room || state.status == .tight else { return }
        let usable = state.upper + (state.secondUpper >= 64 ? state.secondUpper : 0)
        if amount == 0, state.held == DeckPoolLayout.phantomWindow, usable >= DeckPoolLayout.phantomMain {
            fallback = EarlySpace.below(592, available: state.lower, top: base - state.lowerSkip)
        }
        let staged = amount > 0 ? amount : (fallback?.amount ?? 0)
        summary += "pbzLowerMiB=\(state.lower)\npbzStagedMiB=\(staged)\n"
            + "pbzUpperMiB=\(usable)\npbzLeadMiB=\(state.leadingUpper)\n"
        // The constructor holds the lead, but a second run above the stack
        // can fill up while the library is open. Share Wukong's reservation
        // when it ends at the same address. Only lease otherwise free pages.
        guard staged >= 400, state.held == DeckPoolLayout.phantomWindow,
              let second = DeckPoolLayout.phantomTail(lead: state.leadingUpper, following: state.followingUpper),
              state.prefix >= DeckPoolLayout.phantomMain - second else { return }
        let top = base + 1024 * WukongCheck.m - state.followingSkip
        let shared = upper.end == top ? min(upper.amount, second) : 0
        if shared < second {
            // Wukong may already own the last 252 MiB. Keep that lease
            // intact and acquire only the adjacent 20 MiB as a separate hold.
            let missing = second - shared
            phantomUpper = EarlySpace.exact(missing, top: top - shared * WukongCheck.m)
            guard phantomUpper?.amount == missing else { return }
            if shared > 0 { summary += "pbzTailExtensionMiB=\(missing)\n" }
        }
        phantomLargeTail = second == DeckPoolLayout.phantomLarge
        summary += "pbzPairTailMiB=\(second)\n"
    }

    // Old installs already have a measured per-title profile. On a fresh
    // install offer the same geometry only for the known, non-relocatable PE.
    static func prepare(documents: URL, support: URL, state: WukongCheck.Result) -> DeckSpaceLease {
        if state.status == .skipped, canUseDefaults(documents: documents, support: support) {
            return DeckSpaceLease(state: WukongCheck.probe(), size: 592, automatic: true)
        }
        let eligible = state.status == .room || state.status == .tight
        let amount = eligible ? EarlySpace.readSetting(support: support) : 0
        return DeckSpaceLease(state: state, size: amount)
    }

    static func canUseDefaults(documents: URL, support: URL) -> Bool {
        let program = documents.appendingPathComponent(WukongCheck.path)
        guard let file = try? FileHandle(forReadingFrom: program) else { return false }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 4096), WukongCheck.sameImageLayout(header) else { return false }
        return DeckPoolLayout.permitsDefaults(documents.appendingPathComponent("bcd.cfg"))
            && DeckPoolLayout.permitsDefaults(support.appendingPathComponent(WukongCheck.profilePath))
    }

    init(state original: WukongCheck.Result, size: Int, automatic: Bool = false,
         base: Int = WukongCheck.base, high: Int = WukongCheck.high) {
        self.automatic = automatic
        var state = original
        let eligible = EarlySpace.choices.contains(size) && (state.status == .room || state.status == .tight)
        requested = eligible ? size : 0
        // A 16 MiB step can leave a free 4 MiB sliver. Claim it only at
        // the exact hint. Never assume that an empty-looking span is ours.
        let missing = eligible && state.held == 704 ? 4 : 0
        tail = EarlySpace.exact(missing, top: base + WukongCheck.needed * WukongCheck.m)
        state.held += tail.amount
        let target = DeckPoolLayout.upper(held: state.held, extra: state.prefix,
                                          top: state.upper, allowPair: eligible) ?? 0
        // Use the end of the measured range. A small native allocation can
        // separate a large lower run from the executable window.
        lower = EarlySpace.best(requested, state: state, top: base - state.lowerSkip, upperMiB: target)
        upper = EarlySpace.exact(lower.amount > 0 ? target : 0, top: high)
        if upper.amount == 0 { lower.release() }
        amount = lower.amount
        split = amount > 0 && upper.amount == DeckPoolLayout.suffix
        let prefix = split ? DeckPoolLayout.prefix : 0
        summary = original.summary + "inputMiB=\(requested)\nstagedMiB=\(amount)\nupperHoldMiB=\(upper.amount)\n"
            + "upperPrefixMiB=\(prefix)\ntailHoldMiB=\(tail.amount)\nafterWindowMiB=\(state.held)\n"
            + "stackOverlap=\(original.stackOverlap)\nlease=until-pool\n"
    }

    // Register exactly once, before the UI can request a pool. A different
    // title must also return all ranges, without opting into the pair.
    func arm() {
        lock.lock()
        defer { lock.unlock() }
        guard !returned, observer == nil, automatic || amount > 0 || tail.amount > 0 || pending != nil || macSpace != nil
            || pursuitPending || recoveredHead != nil || recoveredRun != nil || (fallback?.amount ?? 0) > 0 else { return }
        observer = NotificationCenter.default.addObserver(forName: DeckPoolLayout.handoff,
                                                           object: nil, queue: nil) { [self] note in
            guard let reply = note.object as? NSMutableDictionary else { return }
            if reply["query"] as? Bool == true {
                reply["default"] = automatic
                return
            }
            if giveBack() {
                if split { reply["split"] = true }
                if phantomLargeTail { reply["phantomLargeTail"] = true }
            }
        }
    }

    @discardableResult func giveBack() -> Bool {
        lock.lock()
        guard !returned else { lock.unlock(); return false }
        let token = observer
        observer = nil
        returned = true
        lock.unlock()
        if let token { NotificationCenter.default.removeObserver(token) }
        let lo = lower.release(), hi = upper.release(), last = tail.release()
        let extra = fallback?.release() ?? true
        let pbz = phantomUpper?.release() ?? true
        let run = recoveredRun?.release() ?? true
        let head = recoveredHead?.release() ?? true
        let mac = macSpace?.release() ?? true
        let pursuit = pursuitUpper?.release() ?? true
        return lo && hi && last && extra && pbz && run && head && mac && pursuit
    }
}
