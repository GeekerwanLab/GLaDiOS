// Run with ConfigCatalog + BCDConfigEntry/BCDSettingsChoice from this build.
import Foundation

private extension DeckOptionGuide {
    func matches(_ entry: BCDConfigEntry, term: String) -> Bool {
        matches(entry,term: Self.searchKey(term))
    }
}

@main enum OptionChecks {
    @MainActor static func main() {
        let page = DeckOptionGuide()
        var seen = Set<String>()
        let all = ConfigCatalog.generated.map { spec -> BCDConfigEntry in
            let kind: BCDConfigEntry.Kind
            switch spec.kind {
            case .bool:kind = .toggle
            case .int:kind = .number
            case .text:kind = .text
            case .choice:kind = .choice
            }
            return .init(key:spec.key,title:spec.title,kind:kind,defaultValue:spec.defaultValue,
                         category:spec.category,note:spec.note,choices:spec.choices.map { .init(value:$0.value,label:$0.label) })
        }
        let strict = !CommandLine.arguments.contains("--partial")
        #if CHECK_FEX_OPTIONS
        let controls = ["SCALAR","SIMD","BITFIELDS","LEA","BRANCH_MOVES","SETCC"].map { "env.GLADIOS_FEX_" + $0 }
        let rip = ["env.GLADIOS_FEX_RIP_LOADS"]
        let vector = ["env.GLADIOS_FEX_MOVMSKPS", "env.GLADIOS_FEX_BLEND_MASK"]
        let wow = ["env.GLADIOS_FEX_WOW64_ABSOLUTE_LOADS"]
        let mask = ["env.GLADIOS_FEX_SCALAR_MASK"]
        let integer = ["NARROW_COMPARE", "MOVZX_SHR", "SHIFT_ALU", "PRODUCT_ALU"].map { "env.GLADIOS_FEX_" + $0 }
        let known = Set([controls, rip, vector, wow, mask, integer].joined())
        let scalarOnly: Set<String> = ["research-scalar", "research-scalar-rip", "research-wow64-absolute",
                                       "research-scalar-mask", "research-integer"]
        precondition(Set(DeckFEXOptions.automatic.keys) == scalarOnly.union(["research-vector"]))
        precondition(DeckOptionGuide.translationEntries(profile:nil).isEmpty)
        for profile in ["unsupported", "template", "optimized", "optimized-wow64-lto", "optimized-lto",
                        "optimized-wide-lto", "optimized-core-feedback", "block-links-lifetime",
                        "research", "vector",
                        "research-vector-rip", "research-scalar-mask-integer"] {
            precondition(DeckOptionGuide.translationEntries(profile:profile).isEmpty)
            for rule in DeckFEXOptions.automatic.values {
                precondition(DeckFEXOptions.defaults(profile:profile, series:rule.series).isEmpty)
                precondition(DeckOptionGuide.translationEntries(profile:profile, series:rule.series).isEmpty)
            }
        }
        for (profile, value, extra) in [("standard", "0", [String]()), ("experimental", "1", []),
                                        ("standard-apple-m1", "0", []),
                                        ("research-scalar", "0", []), ("research-scalar-rip", "0", rip),
                                        ("research-vector", "0", vector), ("research-wow64-absolute", "0", wow),
                                        ("research-scalar-mask", "0", mask), ("research-integer", "0", integer)] {
            let page = DeckOptionGuide()
            let rule = DeckFEXOptions.automatic[profile]
            let enabled = profile == "research-vector" ? [controls[0]] + vector : (scalarOnly.contains(profile) ? [controls[0]] : [])
            for (other, foreign) in DeckFEXOptions.automatic where other != profile {
                precondition(DeckFEXOptions.defaults(profile: profile, series: foreign.series).isEmpty)
            }
            precondition(DeckFEXOptions.defaults(profile:profile, series:nil).isEmpty)
            precondition(DeckFEXOptions.defaults(profile:profile, series:"other").isEmpty)
            let rows = DeckOptionGuide.translationEntries(profile:profile, series:rule?.series)
            precondition(rows.map(\.key) == controls + extra)
            let stored = [controls[0]:"", controls[1]:value, rip[0]:"0", wow[0]:"1"]
            precondition(page.entries(rows, matching: Data(), overrides: stored) ==
                         rows.filter { stored.keys.contains($0.key) })
            for row in rows {
                let expected = enabled.contains(row.key) ? "1" : value
                precondition(row.kind == .toggle && row.defaultValue == expected && row.category == "x86 emulation (FEX)")
                let display = page.display(row,technical:false)
                let technical = page.display(row,technical:true)
                precondition(display.title.contains("实验") && display.note.contains("重启 GLaDiOS"))
                precondition(display.key == row.key && display.kind == .toggle && display.defaultValue == expected)
                precondition(page.matches(row,term:"gladios_fex") && page.matches(row,term:display.title))
                precondition(page.matches(row,term:display.note), "Missing visible note for \(profile) \(row.key)")
                precondition(technical.note == row.note && page.matches(row,term:technical.note))
                let scalar = row.key == "env.GLADIOS_FEX_SCALAR"
                let researchScalar = scalar && profile.hasPrefix("research-")
                let english = page.display(row, technical: false, in: .english)
                precondition(english.title == row.title && english.key == row.key)
                let manual = scalar && ["research-wow64-absolute", "research-scalar-mask", "research-integer"].contains(profile)
                precondition(display.note.contains("开启 SIMD") == manual)
                precondition(english.note.contains("With SIMD on") == manual)
                precondition(english.note.contains("across blocks") == researchScalar)
                precondition(page.matches(row, term: english.note))
                precondition(page.matches(row, term: "initial translation may take longer") == researchScalar)
                precondition(page.display(row, technical: true, in: .english) == row)
                precondition(display.title.contains("跨基本块") == researchScalar)
                precondition(display.note.contains("首次转译耗时") == researchScalar)
                precondition(page.matches(row,term:"首次转译耗时") == researchScalar)
                if scalar { precondition(page.matches(row,term:"高位为零")) }
                if mask.contains(row.key) {
                    precondition(display.note.contains("标量运算") && display.note.contains("AFP 关闭"))
                    precondition(display.note.contains("不会自动开启") && technical.note.contains("AFP is off"))
                    precondition(page.matches(row,term:"BLENDVPS"))
                }
                if wow.contains(row.key) {
                    precondition(display.note.contains("32 位") && display.note.contains("变慢"))
                }
                if vector.contains(row.key) {
                    let mnemonic = row.key.hasSuffix("MOVMSKPS") ? "MOVMSKPS" : "BLENDV"
                    precondition(display.title.contains(mnemonic) && page.matches(row,term:mnemonic.lowercased()))
                }
            }
        }
        // The unbundled test executable has no profile, just like a template build.
        precondition(known == DeckFEXOptions.keys)
        precondition(ConfigCatalog.keys.isDisjoint(with:known))
        precondition(page.entries(all, matching: DeckOptionGuide.searchKey("GLADIOS_FEX")).isEmpty)
        precondition(page.entries(all, matching: DeckOptionGuide.searchKey("首次转译耗时")).isEmpty)
        #endif
        var count = 0
        for entry in all {
            precondition(seen.insert(entry.key).inserted)
            let ui = page.display(entry,technical:false)
            let original = page.display(entry,technical:true)
            for translated in [original,ui] {
                precondition(translated.key == entry.key && translated.category == entry.category)
                precondition(translated.defaultValue == entry.defaultValue && translated.kind == entry.kind)
                precondition(translated.choices.map(\.value) == entry.choices.map(\.value))
            }
            if !entry.note.isEmpty { precondition(original.note == entry.note) }
            let label = ui.title.range(of:"[一-龥]",options:.regularExpression) != nil
            if label { count += 1 }
            if strict {
                precondition(label,"Missing title for \(entry.key)")
                precondition(!ui.title.contains("BCD") && !ui.note.contains("BCD"))
                if !entry.note.isEmpty { precondition(!ui.note.isEmpty) }
            }
            precondition(page.matches(entry,term:entry.key.lowercased()))
            precondition(page.matches(entry,term:ui.title.lowercased()))
            precondition(page.matches(entry,term:ui.note) && page.matches(entry,term:original.note))
            precondition(page.matches(entry,term:page.category(entry.category).lowercased()))
        }
        precondition(count > 50 && seen == ConfigCatalog.keys)
        let keys = all.map(\.key)
        for key in keys where key.hasPrefix("env.BCD_") {
            let shown = BCDSettingsText.key(key)
            precondition(!shown.contains("BCD") && shown.hasPrefix("env."))
            precondition(keys.filter { BCDSettingsText.key($0).lowercased() == shown.lowercased() } == [key])
            precondition(BCDSettingsText.realKey(shown, known: keys) == key)
            precondition(BCDSettingsText.realKey(key, known: keys) == key)
            precondition(page.matches(all.first { $0.key == key }!, term: shown))
        }
        precondition(BCDSettingsText.key("env.BCD_CUSTOM_USER_KEY") == "env.BCD_CUSTOM_USER_KEY")
        // Short display names must still resolve to the original configuration keys.
        let runtime = "env.MADEIRA_XINPUT"
        precondition(BCDSettingsText.simpleEnvironmentKey(runtime) == "env.XINPUT")
        precondition(BCDSettingsText.realKey(" ENV.xinput ", known: [runtime]) == runtime)
        precondition(BCDSettingsText.realKey("env.XINPUT", known: [runtime, "env.XINPUT"]) == "env.XINPUT")
        for key in keys where key.hasPrefix("env.MADEIRA_") {
            precondition(BCDSettingsText.key(key).utf8.elementsEqual(BCDSettingsText.scrub(key).utf8))
        }
        for key in ["env.MADEIRA_MADEIRA_TEST", "env.MADEIRA_MadeiraMode", "env.MADEIRA_madeira.cfg",
                    "env.MADEIRA_音量", "env.MADEIRA_", "custom.MADEIRA_XINPUT"] {
            precondition(BCDSettingsText.simpleEnvironmentKey(key) == nil)
            precondition(BCDSettingsText.key(key).utf8.elementsEqual(BCDSettingsText.scrub(key).utf8))
        }
        let probe = all.first { $0.key == "async-submit" }!
        for term in ["异步提交","asynchronous submission","async-submit","direct3d 12"] {
            precondition(page.matches(probe,term:term))
        }
        precondition(!page.matches(probe,term:"手柄"))
        precondition(page.matches(all.first { $0.key=="env.MADEIRA_XINPUT" }!,term:"env.xinput"))
        let arbitrary=BCDConfigEntry(key:"user.custom",title:"User",kind:.text,defaultValue:"",category:"",note:"自由",choices:[])
        precondition(page.display(arbitrary,technical:false) == arbitrary)
        precondition(DeckOptionGuide.searchKey("CAFÉ") == DeckOptionGuide.searchKey("cafe\u{301}"))
        precondition(page.matches(probe,term:"ASYNC-Submit"))
        precondition(page.matches(probe,term:""))
        // Filtering is a read-only view over current global keys. Never infer
        // presence from a value, a translated name, or an earlier query.
        var overrides = ["async-submit": probe.defaultValue, "env.MADEIRA_XINPUT": "",
                         "user.custom": "1", "env.GLADIOS_FEX_SCALAR": "0"]
        let saved = overrides
        let empty = Data()
        precondition(page.entries(all, matching: empty, overrides: [:]).isEmpty)
        precondition(page.entries(all, matching: empty, overrides: overrides) ==
                     all.filter { $0.key == "async-submit" || $0.key == "env.MADEIRA_XINPUT" })
        for text in ["异步提交", "asynchronous submission", "ASYNC-SUBMIT"] {
            precondition(page.entries(all, matching: DeckOptionGuide.searchKey(text), overrides: overrides) == [probe])
        }
        let xinput = DeckOptionGuide.searchKey("env.xinput")
        precondition(page.entries(all, matching: xinput, overrides: overrides).map(\.key) == ["env.MADEIRA_XINPUT"])
        let wide = "ｅｎｖ．ｘｉｎｐｕｔ"
        for (text, ascii) in [(wide, "env.xinput"), ("ｅｎｖ．ＭＡＤＥＩＲＡ＿ＸＩＮＰＵＴ", "env.MADEIRA_XINPUT"),
                              ("Env．ＭＡＤＥＩＲＡ_xinput", "env.MADEIRA_XINPUT")] {
            let term = DeckOptionGuide.searchKey(text)
            precondition(page.entries(all, matching: term) == page.entries(all, matching: DeckOptionGuide.searchKey(ascii)))
            precondition(page.entries(all, matching: term, overrides: overrides).map(\.key) == ["env.MADEIRA_XINPUT"])
        }
        precondition(page.matches(probe, term: "ａｓｙｎｃ－ｓｕｂｍｉｔ"))
        precondition(page.matches(probe, term: "Ｄｉｒｅｃｔ３Ｄ １２"))
        precondition(DeckOptionGuide.searchKey("（手柄，１）") == DeckOptionGuide.searchKey("（手柄，1）"))
        precondition(DeckOptionGuide.searchKey("（手柄，１）") != DeckOptionGuide.searchKey("(手柄,1)"))
        precondition(DeckOptionGuide.searchKey("①") != DeckOptionGuide.searchKey("1"))
        precondition(DeckOptionGuide.matchesCustomKey("user.鍵1", query: "ｕｓｅｒ．鍵１"))
        precondition(DeckOptionGuide.matchesCustomKey("ｕｓｅｒ．鍵１", query: "user.鍵1"))
        precondition(BCDSettingsText.realKey(wide, known: keys) == wide)
        precondition(page.entries(all, matching: DeckOptionGuide.searchKey("user.custom"), overrides: overrides).isEmpty)
        precondition(overrides == saved)
        overrides.removeValue(forKey: "env.MADEIRA_XINPUT")
        precondition(page.entries(all, matching: xinput, overrides: overrides).isEmpty)
        precondition(page.entries(all, matching: empty, overrides: overrides) == [probe])
        precondition(page.entries(all, matching: empty) == all)
        // Both menu languages work on one page. Changing the selection must
        // re-evaluate the filter without indexing raw values or user text.
        for entry in all where entry.kind == .choice {
            for language in [DeckLanguage.chinese, .english] {
                let menu = page.display(entry, technical: false, in: language)
                for choice in menu.choices {
                    let term = DeckOptionGuide.searchKey(BCDSettingsText.scrub(choice.label))
                    precondition(page.entries([entry], matching: term) == [entry])
                    precondition(page.entries([entry], matching: term, overrides: [entry.key: choice.value]) == [entry])
                }
            }
        }
        var menu = arbitrary
        menu.kind = .choice
        menu.choices = [.init(value: "private-payload", label: "XInput rumble only"), .init(value: "", label: "Off")]
        for text in ["仅 XInput 振动", "XINPUT RUMBLE ONLY", "仅 Ｘｉｎｐｕｔ 振动", "ＸＩＮＰＵＴ RUMBLE ONLY"] {
            let term = DeckOptionGuide.searchKey(text)
            precondition(page.entries([menu], matching: term, overrides: [menu.key: "private-payload"]) == [menu])
            for values in [[menu.key: ""], [menu.key: "unknown"], [:]] {
                precondition(page.entries([menu], matching: term, overrides: values).isEmpty)
            }
        }
        let literal = DeckOptionGuide.searchKey("private-payload")
        for row in [arbitrary, menu] {
            precondition(page.entries([row], matching: literal, overrides: [row.key: "private-payload"]).isEmpty)
        }
        let sampleTerms = ["异步提交","direct3d 12","env.xinput","手柄","dxmt","线程","steam","_","x86","音量","调试","画质","nvapi"]
        for pattern in sampleTerms {
            let term = DeckOptionGuide.searchKey(pattern)
            let matching = page.entries(all, matching: term)
            precondition(page.entries(all, matching: term, overrides: saved) ==
                         matching.filter { saved.keys.contains($0.key) })
            for entry in all {
                let ui=page.display(entry,technical:false)
                let aliases=[entry.key,BCDSettingsText.key(entry.key),entry.title,entry.note,
                             entry.category,page.category(entry.category),ui.title,ui.note]
                let expected=aliases.contains { $0.lowercased().contains(pattern) }
                precondition(page.matches(entry,term:pattern) == expected)
            }
        }
        let captured = all.map { entry in
            let ui=page.display(entry,technical:false)
            let alias=entry.key.replacingOccurrences(of:"env.MADEIRA_",with:"env.")
            return [entry.key,alias,entry.title,entry.note,entry.category,page.category(entry.category),ui.title,ui.note]
                  .joined(separator:"\n").lowercased()
        }
        let terms=["异步提交","direct3d 12","env.xinput","手柄"]
        let raw = captured.map { Data($0.utf8) }
        let before=ProcessInfo.processInfo.systemUptime
        var want=0
        for _ in 0..<20 { for pattern in terms {
            want += captured.filter { $0.contains(pattern) }.count
        }}
        let pre=ProcessInfo.processInfo.systemUptime
        var compared=0
        for _ in 0..<20 { for pattern in terms {
            let needle=Data(pattern.utf8)
            compared += raw.filter { $0.range(of:needle) != nil }.count
        }}
        let start=ProcessInfo.processInfo.systemUptime
        var hits=0
        for _ in 0..<20 {
            for pattern in ["异步提交","direct3d 12","env.xinput","手柄"] {
                let term=DeckOptionGuide.searchKey(pattern)
                hits += all.filter { page.matches($0,term:term) }.count
            }
        }
        let spent=ProcessInfo.processInfo.systemUptime-start
        precondition(hits==want && hits==compared)
        // Change the language on the same page, retaining its search index.
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var english = domain
        english[DeckLanguage.Preference.key] = "en"
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(english, forName: UserDefaults.argumentDomain)
        DeckLanguage.refresh()
        precondition(DeckLanguage.current == .english)
        for entry in all {
            let display = page.display(entry, technical: false)
            precondition(display == entry && page.category(entry.category) == entry.category)
            let text = [display.title, display.note] + display.choices.map(\.label)
            precondition(text.joined().range(of:"[一-龥]", options:.regularExpression) == nil, entry.key)
        }
        precondition(page.matches(probe, term: "异步提交"))
        precondition(page.matches(probe, term: "asynchronous submission"))
        print(String(format:"Same data Swift.contains %.3f ms, Data.range %.3f ms",(pre-before)*1000/80,(start-pre)*1000/80))
        print("Checked \(all.count) settings, \(count) localized, \(all.flatMap(\.choices).count) choice payloads, \(hits) matches")
        print(String(format:"Host mean for one full warm search %.3f ms",spent*1000/80))
    }
}
