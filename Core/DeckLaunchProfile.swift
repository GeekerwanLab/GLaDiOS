import Foundation

/// The fixed executable range, main pool and translation code space are
/// per-title address-space measurements. None estimates free physical RAM.
struct DeckLaunchProfile: Equatable, Sendable {
    enum Place: Equatable, Sendable { case absent, measuring, clear, busy }
    enum Pool: Equatable, Sendable { case unmeasured, reserved, reduced, waiting }
    static func supported(_ steamID: Int?) -> Bool {
        steamID == 2358720 || steamID == DeckPoolLayout.phantomID || steamID == DeckPoolLayout.stellarBladeID
    }
    var image: Place = .absent
    private(set) var phantom = false
    private var requiredWindow = DeckPoolLayout.window
    private(set) var leadMiB: Int?
    private(set) var shortMain = false
    var caution: Bool { image == .busy || pool == .reduced }
    var pool: Pool = .unmeasured
    var lower: Int?
    var upper: Int?
    var staged: Int?
    var window: Int?
    private(set) var leased = false
    private(set) var split = false
    private(set) var stackOverlap = false
    private(set) var mainMiB: Int?
    private(set) var codeMiB: Int?
    var tested: Bool { image == .clear && pool == .reserved }
    var message: String? {
        switch image {
        case .absent: nil
        case .busy: stackOverlap ? deckText("系统线程栈与游戏地址重叠 · 需重开", "System stack overlaps game memory · Reopen app") : deckText("固定地址被占用 · 需重开", "Fixed address in use · Reopen app")
        case .measuring: deckText("正在检查启动条件", "Checking launch requirements…")
        // Stellar Blade has a conflict check only. No pool has been reserved.
        case .clear where requiredWindow == DeckPoolLayout.stellarBladeWindow: nil
        case .clear:
            switch pool {
            case .waiting: deckText("正在确认代码区", "Checking code space…")
            case .reduced: shortMain ? deckText("主池连续空间偏小 · 建议重开", "Limited contiguous space · Reopen app") : deckText("固定地址可用 · 代码区偏小", "Fixed address available · Limited code space")
            case .reserved: phantom && split ? deckText("主池分段已预留 · 大段在后", "Split main pool reserved · Larger block last") :
                    phantom ? deckText("固定地址可用 · 代码区已预留", "Fixed address available · Code space reserved") :
                    leased ? (split ? deckText("启动空间已预留 · 分段主池", "Launch space reserved · Split main pool") : deckText("启动空间已预留", "Launch space reserved")) : deckText("启动空间可用", "Launch space available")
            case .unmeasured: deckText("固定地址可用 · 代码区未确认", "Fixed address available · Code space unconfirmed")
            }
        }
    }
    var detail: String {
        func size(_ value: Int?) -> String { value.map { "\($0) MiB" } ?? deckText("未确认", "Unconfirmed") }
        if image == .busy {
            let required = requiredWindow
            return deckText("游戏需要连续的 \(required) MiB。请从多任务界面退出 GLaDiOS 后重开，调大内存上限无效。",
                    "The game needs \(required) MiB of contiguous space. Close GLaDiOS in the app switcher and reopen it. Raising the memory limit won’t help.")
        }
        if phantom, image == .clear {
            if split {
                return deckText("游戏 \(size(window))  ·  主池 \(DeckPoolLayout.phantomSmall) + \(DeckPoolLayout.phantomLarge) MiB  ·  预留代码区 \(size(codeMiB))",
                        "Game \(size(window))  ·  Main pool \(DeckPoolLayout.phantomSmall) + \(DeckPoolLayout.phantomLarge) MiB  ·  Reserved code space \(size(codeMiB))")
            }
            return deckText("游戏 \(size(window))  ·  首段可用 \(size(leadMiB))  ·  预留代码区 \(size(codeMiB))",
                    "Game \(size(window))  ·  First block available \(size(leadMiB))  ·  Reserved code space \(size(codeMiB))")
        }
        if leased, image == .clear, let mainMiB, let codeMiB {
            let layout = split ? "\(DeckPoolLayout.prefix) + \(DeckPoolLayout.suffix) MiB" : size(mainMiB)
            return deckText("游戏 \(size(window))  ·  主池 \(layout)  ·  预留代码区 \(size(codeMiB))", "Game \(size(window))  ·  Main pool \(layout)  ·  Reserved code space \(size(codeMiB))")
        }
        return deckText("固定区域 \(size(window))  ·  上部 \(size(upper))  ·  下部 \(size(lower))", "Fixed region \(size(window))  ·  Upper \(size(upper))  ·  Lower \(size(lower))")
    }
    init() {}
    init(_ contents: String, steamID: Int = 2358720) {
        guard Self.supported(steamID) else { return }
        guard contents.utf8.count < 8192 else { return }
        var values: [String:String] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
            guard pair.count == 2 else { continue }
            values[String(pair[0])] = String(pair[1])
        }
        func number(_ key: String) -> Int? {
            guard let raw = values[key], let n = Int(raw), (0...16384).contains(n) else { return nil }
            return n
        }
        guard values["edition"]?.hasPrefix("1023-local-") == true else { return }
        if steamID == DeckPoolLayout.stellarBladeID {
            guard number("sbWindowMiB") == DeckPoolLayout.stellarBladeWindow else { return }
            requiredWindow = DeckPoolLayout.stellarBladeWindow
            if values["sbFit"] == "blocked" {
                stackOverlap = values["sbStack"] == "true"
                image = .busy
            } else if values["sbFit"] == "clear" {
                image = .clear
            }
            return
        }
        if steamID == DeckPoolLayout.phantomID {
            phantom = true
            requiredWindow = DeckPoolLayout.phantomWindow
            guard let fit = values["pbzFit"] else { return }
            window = number("pbzHeldMiB")
            if fit == "blocked" {
                stackOverlap = values["pbzStack"] == "true"
                image = .busy
                return
            }
            guard fit == "room" || fit == "tight" else { return }
            if values["state"] == "starting" { image = .measuring; pool = .waiting; return }
            guard window == DeckPoolLayout.phantomWindow else { return }
            image = .clear
            guard let hi = number("pbzUpperMiB"), hi <= 1024 - DeckPoolLayout.phantomWindow,
                  let lead = number("pbzLeadMiB"), lead <= hi,
                  let lo = number("pbzLowerMiB"), lo <= 624,
                  let held = number("pbzStagedMiB"), held <= lo else { return }
            lower = lo
            upper = hi
            leadMiB = lead
            staged = held
            // Only count an alternate plan when BOTH upper ranges are held.
            // Older launchers report estimates only and keep the old warning.
            split = held >= 400 && number("pbzPairTailMiB") == DeckPoolLayout.phantomLarge
                && DeckPoolLayout.phantomTail(lead: lead, following: hi - lead) == DeckPoolLayout.phantomLarge
            if split { mainMiB = DeckPoolLayout.phantomMain }
            shortMain = hi < DeckPoolLayout.phantomMain || (lead < DeckPoolLayout.phantomLarge && !split)
            if held >= 224 {
                leased = true
                codeMiB = held - DeckPoolLayout.margin
            }
            pool = shortMain || held < 400 ? .reduced : .reserved
            return
        }
        let fit = values["fit"]
        window = number("afterWindowMiB") ?? number("heldMiB")
        lower = number("afterLowMiB") ?? number("lowMiB")
        upper = number("afterHighMiB") ?? number("highMiB")
        staged = number("stagedMiB")
        if fit == "blocked" {
            stackOverlap = values["stackOverlap"] == "true"
            image = .busy
            return
        }
        guard fit == "room" || fit == "tight" else { return }
        if values["state"] == "starting" { image = .measuring; pool = .waiting; return }
        guard window == 708 else {
            if let window, window < 708 { image = .busy }
            return
        }
        image = .clear
        if values["lease"] == "until-pool" {
            // Never add spare space to the total. The head is protected by the
            // original constructor and the suffix by a separate exact mapping.
            guard let held = number("heldMiB"), let tail = number("tailHoldMiB"),
                  (held == 708 && tail == 0) || (held == 704 && tail == 4),
                  let staged, let free = number("lowMiB"), let high = number("highMiB"),
                  let head = number("upperPrefixMiB"), let upperHold = number("upperHoldMiB"),
                  upperHold <= high, staged <= free else { return }
            let pair = head == DeckPoolLayout.prefix && upperHold == DeckPoolLayout.suffix
            guard pair || (head == 0 && upperHold == DeckPoolLayout.main) else {
                if fit == "tight" || high < DeckPoolLayout.main || free < 400 { pool = .reduced }
                return
            }
            guard staged >= DeckPoolLayout.margin, staged <= 624 else { return }
            leased = true
            split = pair
            mainMiB = head + upperHold
            codeMiB = staged - DeckPoolLayout.margin
            pool = staged >= 400 ? .reserved : .reduced
            return
        }
        guard values["released"] == "true" else { return }
        if let high = number("afterHighMiB"), let low = number("afterLowMiB"),
           number("afterWindowMiB") == 708, high >= 280, low >= 400,
           (staged ?? 0) > 0, (number("upperHoldMiB") ?? 0) >= 280 {
            pool = .reserved
        } else if fit == "tight" || (upper ?? 280) < 280 || (lower ?? 400) < 400 {
            pool = .reduced
        }
    }
}
