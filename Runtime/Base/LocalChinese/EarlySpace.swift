// SPDX-License-Identifier: GPL-3.0-only
// Local 2026-12-22. Exact-hint, no-access reservations for the verified launch profile.
// This code never allocates executable pages or writes there. It has no access
// to the emulator's own allocation or to the contents of any mapping.
import Darwin
import Foundation

final class EarlySpace {
    static let choices = [192,224,256,288,320,336,352,384,416,448,480,512,544,576,592]
    static let mainMiB = 280
    static let key = "BCD_WK_TEST_LOW_MIB"
    private var address: UnsafeMutableRawPointer?
    private var bytes = 0
    let requested: Int
    var amount: Int { bytes >> 20 }
    var end: Int? { address.map { Int(bitPattern: $0) + bytes } }

    static func setting(override: String?, text: String?) -> Int {
        guard let text, text.utf8.count <= 8192 else { return 0 }
        let lines = text.split(whereSeparator: { $0.isNewline }).map { $0.filter { !$0.isWhitespace } }
        for pair in ["pool-above-window=1", "pool=\(mainMiB)", "exe-window-mb=708", "pool-page-fit=1",
                     "pool-low=1", "pool-low-margin=32", "pool-split=1"] {
            let key = pair.prefix(through: pair.firstIndex(of: "=")!)
            guard lines.filter({ $0.hasPrefix(key) }) == [pair] else { return 0 }
        }
        let key = "env.BCD_WK_EARLY_MIB="
        let values = lines.filter { $0.hasPrefix(key) }
        let saved = values.count == 1 ? String(values[0].dropFirst(key.count)) : ""
        guard let mb = Int(override ?? saved), choices.contains(mb) else { return 0 }
        return mb
    }
    static func readSetting(support: URL) -> Int {
        let file = support.appendingPathComponent(WukongCheck.profilePath)
        guard let handle = try? FileHandle(forReadingFrom: file) else { return 0 }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount:8193) else { return 0 }
        return setting(override: ProcessInfo.processInfo.environment[key], text: String(data:data, encoding:.utf8))
    }
    static func start(support: URL, state: WukongCheck.Result) -> EarlySpace {
        guard state.status == .room || state.status == .tight else { return EarlySpace(0) }
        return best(readSetting(support: support), state: state)
    }
    static func best(_ size: Int, state: WukongCheck.Result, top: Int = WukongCheck.base,
                     upperMiB: Int = mainMiB) -> EarlySpace {
        guard choices.contains(size), state.status == .room || state.status == .tight,
              state.held == WukongCheck.needed, [252,mainMiB].contains(upperMiB),
              state.upper >= upperMiB else { return EarlySpace(0, requested: size) }
        return below(size, available: state.lower, top: top)
    }
    static func below(_ size: Int, available: Int, top: Int) -> EarlySpace {
        guard choices.contains(size), available >= 224 else { return EarlySpace(0, requested: size) }
        // lower is the largest observed gap. It might not end at the game window.
        // Only accept a successful reservation at the exact hint, then try smaller sizes.
        let fit = min(size, available - 32)
        guard fit >= 192 else { return EarlySpace(0, requested: size) }
        // Keep the full measured run, even between two menu presets. Smaller
        // retries are only necessary if it changed after the first census.
        for candidate in [fit] + choices.reversed().filter({ $0 < fit }) {
            let trial = EarlySpace(candidate, top: top, requested: size)
            if trial.amount > 0 { return trial }
        }
        return EarlySpace(0, requested: size)
    }
    static func exact(_ size: Int, top: Int) -> EarlySpace {
        EarlySpace(size, top: top, main: true)
    }
    // Only fill the missing end of a verified constructor run. Keep the
    // constructor's 16 MiB granularity and the exact, non-overwriting hint.
    static func phantomExtension(from held: Int, through target: Int, base: Int) -> EarlySpace? {
        guard [128,656,752].contains(target), held >= 0, held < target, held % 16 == 0,
              target == 128 ? held == 0 : held >= 128 else { return nil }
        let area = EarlySpace(target - held, top: base + target * WukongCheck.m, main: true, extending: true)
        return area.amount == target - held ? area : nil
    }
    static func upper(_ enable: Bool, top: Int = WukongCheck.high) -> EarlySpace {
        EarlySpace(enable ? mainMiB : 0, top: top, main: true)
    }
    static func title(_ name: String, zh: Bool, state: WukongCheck.Result, missed: Bool) -> String {
        guard missed, state.status == .room, name == "Black Myth: Wukong" || name == "黑神话：悟空"
        else { return state.title(name, zh: zh) }
        return zh ? "未预留 · 黑神话：悟空" : "Not staged · " + name
    }
    convenience init(_ size: Int, top: Int = WukongCheck.base) {
        self.init(size, top: top, requested: size)
    }
    private init(_ size: Int, top: Int = WukongCheck.base, main: Bool = false, requested: Int? = nil,
                 extending: Bool = false) {
        self.requested = requested ?? size
        if main {
            // A 20 MiB prefix can extend our own 252 MiB hold to 272 MiB.
            guard extending || [4,20,176,252,272,Self.mainMiB].contains(size) else { return }
        } else {
            guard Self.choices.contains(self.requested), size >= 192, size <= self.requested else { return }
        }
        let n = (main ? size : size + 32) << 20
        guard top > n, let hint = UnsafeMutableRawPointer(bitPattern:top-n) else { return }
        // No MAP_FIXED, no overwrite. Ignore any arbitrary placement.
        let area = mmap(hint, n, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0)
        guard area != MAP_FAILED else { return }
        guard area == hint else { munmap(area,n);return }
        address = area
        bytes = n
    }
    @discardableResult func release() -> Bool {
        guard let address, bytes > 0 else { return true }
        guard munmap(address,bytes) == 0 else { return false }
        self.address = nil
        bytes = 0
        return true
    }
    deinit { release() }
}
