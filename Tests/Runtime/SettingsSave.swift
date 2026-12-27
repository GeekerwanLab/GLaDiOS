// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Joined to the restored Settings methods by settings_save.py.

enum ConfigCatalog { static let keys = ["d3d9", DeckMetalBackend.key] }
enum RuntimeMemorySyncSettings { static let featuredKeys: Set<String> = ["pool"] }

@MainActor final class LogStore {
    static let shared = LogStore()
    var count = 0
    func log(_ text: String) { count += 1 }
}

@MainActor final class Peer {
    var updates: [[String: String]] = []
    func applySettings(_ values: [String: String]) { updates.append(values) }
    func refreshMaximumRate() {}
}
typealias BCDGraphicsLive = Peer
typealias BCDControlsLive = Peer

@MainActor struct BCDSettingsBackends {
    let graphics, controls: Peer
    let allSettings: BCDAllSettingsLive
}

// Share form fields with the captured confirmation closures, without a window.
@propertyWrapper final class Field<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

@MainActor final class Questions {
    var pending: BCDSettingsConfirm?
    func ask(_ question: BCDSettingsConfirm) { pending = question }
    func answer(_ accept: Bool) {
        let question = pending
        pending = nil
        if accept { question?.choices.first?.run() }
    }
}

@main @MainActor struct Page {
    let backend: BCDAllSettingsLive
    let model = Questions()
    @Field var newKey = ""
    @Field var newValue = ""
    @Field var typing: Bool? = nil
    @Field var resetResult: String? = nil

    static func main() throws {
        let peers = BCDSettingsBackends.make()
        let page = Page(backend: peers.allSettings)
        let graphics = peers.graphics, controls = peers.controls
        let file = MadeiraConfig.url!
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            print(ok ? "PASS" : "FAIL", name)
        }
        func submit(_ key: String, _ value: String) {
            page.newKey = key
            page.newValue = value
            page.add()
        }
        func reset() {
            page.confirmReset()
            page.model.answer(true)
        }

        reset()
        let defaults = page.resetResult
        check("empty reset", defaults != nil && !page.backend.changed)
        page.setOption("d3d9", nil)
        check("already default", page.resetResult == defaults && !page.backend.changed)
        // Missing parent forces the real atomic write to fail. Retry the same draft.
        submit("d3d9", "native")
        check("failed write", !page.backend.changed && LogStore.shared.count == 0
              && page.backend.values.isEmpty && MadeiraConfig.all().isEmpty
              && page.newKey == "d3d9" && page.newValue == "native" && page.resetResult == defaults
              && graphics.updates.isEmpty && controls.updates.isEmpty)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: false)
        submit("d3d9", "native")
        let first = ["d3d9": "native"]
        check("retry", MadeiraConfig.all() == first && page.backend.values == first && page.backend.changed
              && page.newKey.isEmpty && page.newValue.isEmpty)
        check("clear empty-reset notice", page.resetResult == nil)
        check("graphics only", graphics.updates == [first] && controls.updates.isEmpty)

        page.setOption(BCDLiveKey.padMode, "hid")
        let both = ["d3d9": "native", BCDLiveKey.padMode: "hid"]
        check("controls only", MadeiraConfig.all() == both && controls.updates == [both] && graphics.updates == [first])
        // A redundant set would move the first key to the end of the file.
        let saved = try Data(contentsOf: file)
        page.setOption("d3d9", " native ")
        check("same value", try Data(contentsOf: file) == saved && LogStore.shared.count == 2
              && graphics.updates.count == 1 && controls.updates.count == 1)

        reset()
        let restored = page.resetResult
        check("reset peers", restored != nil && MadeiraConfig.all().isEmpty && page.backend.values.isEmpty
              && graphics.updates == [first, [:]] && controls.updates == [both, [:]])
        submit(DeckMetalBackend.key, DeckMetalBackend.enabledValue)
        check("await confirmation", page.model.pending != nil && MadeiraConfig.all().isEmpty && page.resetResult == restored)
        page.model.answer(false)
        check("cancel", page.newKey == DeckMetalBackend.key && page.newValue == DeckMetalBackend.enabledValue
              && page.resetResult == restored && graphics.updates.count == 2 && MadeiraConfig.all().isEmpty)
        submit(DeckMetalBackend.key, DeckMetalBackend.enabledValue)
        page.model.answer(true)
        let enabled = [DeckMetalBackend.key: DeckMetalBackend.enabledValue]
        check("confirm", page.newKey.isEmpty && page.newValue.isEmpty
              && MadeiraConfig.all() == enabled && graphics.updates == [first, [:], enabled])
        check("clear restored notice", page.resetResult == nil)
        if failures > 0 { exit(1) }
    }
}
