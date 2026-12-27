// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// On macOS, compile with the restored BCDTheme.swift and BCDThemeCore.swift.
import Foundation

private final class PaletteDefaults: UserDefaults {
    var flags = [Bool]()
    var saves = 0

    override func set(_ value: Bool, forKey key: String) {
        if key == "bcd.appearance.useEditionPalette" { flags.append(value) }
        super.set(value, forKey: key)
    }

    override func set(_ value: Any?, forKey key: String) {
        if key == "bcd.appearance.v1", value is Data { saves += 1 }
        super.set(value, forKey: key)
    }
}

@main @MainActor enum ThemeColorCheck {
    static func main() async {
        let suite = "ThemeColor-" + UUID().uuidString
        let prefs = PaletteDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let design = BCDInterfaceDesign(defaults: prefs, systemDark: false)
        let store = BCDThemeStore(defaults: prefs, presets: [.original], design: design)
        var failures = 0

        func check(_ label: String, _ ok: Bool) {
            print(ok ? "PASS" : "FAIL", label, "palette", prefs.flags.count, "saves", prefs.saves)
            if !ok { failures += 1 }
        }

        @MainActor func drag(_ label: String, _ flags: [Bool]) async {
            prefs.flags = []
            prefs.saves = 0
            var previews = 0
            for i in 0..<64 {
                let rgb = BCDThemeRGB(red: Double(32 + i) / 255, green: 0.45, blue: 0.78)
                store.setMainColor(rgb)
                if store.displayed.seed == rgb.hex { previews += 1 }
            }
            let immediate = previews == 64 && prefs.saves == 0
            // Wait behind the store's 200 ms trailing save on the same queue.
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { done.resume() }
            }
            let read = BCDThemeStore(defaults: prefs, presets: [.original], design: design)
            check(label, immediate && prefs.flags == flags && prefs.saves == 1
                  && read.displayed == store.displayed && read.draft == store.draft)
        }

        await drag("first drag", [false])
        await drag("return to the same seed", [])
        prefs.flags = []
        store.select(BCDThemeProfile.edition.id)
        check("stock", prefs.flags == [true] && store.displayed == .edition)
        design.edition = false
        await drag("classic", [])
        design.edition = true
        check("return to arcade", store.displayed == .edition)
        if failures != 0 { exit(1) }
    }
}
