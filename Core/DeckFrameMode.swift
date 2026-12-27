// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// UI identifiers only. The compatibility layer still reads its three original
/// switches. An explicit selection is written as one atomic profile edit.
enum DeckFrameMode: String, CaseIterable {
    case off = "", metal = "1"
    case video2 = "vt1", video4 = "vt3"
    case lossless2 = "ls1", lossless3 = "ls2", lossless4 = "ls3"

    static let metalKey = "env.MADEIRA_FRAMEGEN"
    static let videoKey = "vt-interpolation"
    static let losslessKey = "lossless-scaling"
    static let presentKey = "env.MADEIRA_PRESENT_FX"

    var losslessFrames: Int? {
        switch self {
        case .lossless2: 1
        case .lossless3: 2
        case .lossless4: 3
        default: nil
        }
    }

    var videoFrames: Int? {
        switch self {
        case .video2: 1
        case .video4: 3
        default: nil
        }
    }

    /// Keep older files readable. In a legacy mixed profile the engine tries
    /// Lossless first, then VideoToolbox, then MetalFX. Never rewrite on read.
    static func selected(_ values: [String:String], global: [String:String] = [:]) -> Self {
        func effective(_ key: String) -> String? {
            if let local = values[key], !local.isEmpty { return local }
            return global[key]
        }
        if let count = Int(effective(losslessKey) ?? ""), (1...3).contains(count) {
            return count == 1 ? .lossless2 : count == 2 ? .lossless3 : .lossless4
        }
        if values[videoKey] == "1" { return .video2 }
        if values[videoKey] == "3" { return .video4 }
        return effective(metalKey) == "1" ? .metal : .off
    }

    static func choices(metal: Bool, video: Bool, lossless: Bool, current: Self) -> [Self] {
        allCases.filter { mode in
            if mode == .off || mode == current { return true }
            if mode == .metal { return metal }
            return mode.videoFrames != nil ? video : lossless
        }
    }

    /// Never combine live generators. A different pipeline or VideoToolbox
    /// multiplier takes effect when the next session has allocated its resources.
    enum Session: Equatable {
        case locked, metal, video(Int), lossless

        func accepts(_ choice: DeckFrameMode) -> Bool {
            switch self {
            case .locked: false
            case .metal: choice == .off || choice == .metal
            case .video(let n): choice == .off || choice.videoFrames == n
            case .lossless: choice == .off || choice.losslessFrames != nil
            }
        }
    }

    func updating(_ source: String, global: [String:String] = [:]) -> String {
        var keys: Set<String> = [Self.metalKey, Self.videoKey, Self.losslessKey]
        if videoFrames != nil { keys.insert(Self.presentKey) }
        let (body, newline, _) = DeckFXFile.removing(keys, from: source)
        var output = body
        if self == .metal {
            output += Self.metalKey + " = 1" + newline
        } else if global[Self.metalKey] == "1" {
            output += Self.metalKey + " = 0" + newline
        }
        if let count = videoFrames {
            output += Self.videoKey + " = \(count)" + newline
            output += Self.presentKey + " = 1" + newline
        }
        if let count = losslessFrames {
            output += Self.losslessKey + " = \(count)" + newline
        } else if let n = Int(global[Self.losslessKey] ?? ""), (1...3).contains(n) {
            output += Self.losslessKey + " = 0" + newline
        }
        return output
    }
}
