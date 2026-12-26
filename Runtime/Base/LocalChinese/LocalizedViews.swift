// SPDX-License-Identifier: GPL-3.0-only
// Local Chinese edition, 2026-12-17. These views only localize displayed strings.
import SwiftUI
import Foundation

extension Text {
    @_silgen_name("bcd_zh_text")
    public init<S: StringProtocol>(bcdTitle title: S) {
        self.init(verbatim: ChineseInterface.display(String(title)))
    }
}
extension Label where Title == Text, Icon == Image {
    @_silgen_name("bcd_zh_label")
    public init<S: StringProtocol>(bcdTitle title: S, systemImage: String) {
        self.init(ChineseInterface.display(String(title)), systemImage: systemImage)
    }
}
extension Button where Label == Text {
    @_silgen_name("bcd_zh_button")
    public init<S: StringProtocol>(bcdTitle title: S, action: @escaping @MainActor () -> Void) {
        self.init(ChineseInterface.display(String(title)), action: action)
    }
    @_silgen_name("bcd_zh_role")
    public init<S: StringProtocol>(bcdTitle title: S, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        self.init(ChineseInterface.display(String(title)), role: role, action: action)
    }
}
extension TextField where Label == Text {
    @_silgen_name("bcd_zh_field")
    public init<S: StringProtocol>(bcdTitle title: S, text: Binding<String>, axis: Axis) {
        self.init(ChineseInterface.display(String(title)), text: text, axis: axis)
    }
    @_silgen_name("bcd_zh_edit")
    public init<S: StringProtocol>(bcdTitle title: S, text: Binding<String>,
                                   onEditingChanged: @escaping (Bool) -> Void, onCommit: @escaping () -> Void) {
        self.init(ChineseInterface.display(String(title)), text: text,
                  onEditingChanged: onEditingChanged, onCommit: onCommit)
    }
}
