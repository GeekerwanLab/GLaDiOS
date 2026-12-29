// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// A snapshot for the primary Install action. Never reserve space or predict success.
struct DeckInstallSpace {
    let estimate: Int64?
    let available: Int64?
    private let external: Bool
    private let drive: String?

    init(estimate: Int64?, external: Bool, drive: String?, deviceFree: Int64?, externalFree: Int64?) {
        self.estimate = estimate.flatMap { $0 > 0 && $0 < .max ? $0 : nil }
        self.external = external
        self.drive = drive.flatMap { $0.isEmpty ? nil : $0 }
        // A missing external reading must never fall back to the device.
        let free = external ? (self.drive == nil ? nil : externalFree) : deviceFree
        available = free.flatMap { $0 >= 0 && $0 < .max ? $0 : nil }
    }

    // Keep the value and unit together when an accessibility size wraps the line.
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatStyle(style: .file, allowedUnits: value < 1_000 ? .bytes : .all,
                             spellsOutZero: false, locale: DeckLanguage.current.locale).format(value)
            .replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    var line: String {
        let size = estimate.map { deckText("预计占用 \(Self.bytes($0))", "Estimated install size \(Self.bytes($0))") }
            ?? deckText("安装大小未知", "Install size unknown")
        let place: String
        if external {
            place = drive.map { deckText("「\($0)」", "“\($0)”") } ?? deckText("外置存储", "external drive")
        } else {
            place = deckText("本机", "this device")
        }
        let room = available.map { deckText("\(place)可用 \(Self.bytes($0))", "\(Self.bytes($0)) free on \(place)") }
            ?? deckText("\(place)可用空间未知", "Free space on \(place) unknown")
        return size + " · " + room
    }

    var warning: String? {
        guard let estimate, let available, estimate > available else { return nil }
        if Self.bytes(estimate) == Self.bytes(available) {
            return deckText("空间可能不足，请为临时文件预留空间。", "Space may be tight. Allow room for temporary files.")
        }
        let gap = Self.bytes(estimate - available)
        return deckText("预计还差 \(gap)，请另留临时空间。",
                        "About \(gap) short. Allow for temporary files.")
    }
}
