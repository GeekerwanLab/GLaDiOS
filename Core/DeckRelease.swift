// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Only the product marker identifies a GLaDiOS release. An older template's
/// short version and numeric build both belong to the compatibility layer.
struct DeckRelease: Sendable {
    static let current = DeckRelease(info: Bundle.main.infoDictionary)
    let tag: String?

    init(info: [String: Any]?) {
        guard let version = info?["GLaDiOSReleaseVersion"] as? String,
              version.range(of: #"\A(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?\z"#,
                            options: .regularExpression) != nil else {
            tag = nil
            return
        }
        tag = "v" + version
    }

    // Resolve copy at display time so a language change takes effect immediately.
    var about: String {
        guard let tag else { return deckText("版本未知", "Version unknown") }
        return deckText("版本 \(tag)", "Version \(tag)")
    }

    var title: String {
        if let tag { return "GLaDiOS " + tag }
        return "GLaDiOS · " + about
    }

    static func engineBuild(_ build: Int) -> String {
        deckText("兼容层构建号 \(build)", "Engine build \(build)")
    }
}
