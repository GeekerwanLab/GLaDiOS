import SwiftUI

/// The grid and title band follow the actual window. Stage Manager and split
/// view can change that window without changing device class or orientation.
struct DeckMetrics: Equatable {
    let width: CGFloat
    let height: CGFloat
    let accessibility: Bool
    var inset: CGFloat = 0
    var safeTop: CGFloat = 0
    var headerHeight: CGFloat { bar + safeTop }
    // Keep tabs below the library on narrow phones even when the search
    // keyboard shortens the window. They would overlap the header actions.
    var upright: Bool {
        width < 500 || (height > 500 && (width - 2 * inset < 600 || (accessibility && width < 810)))
    }
    var compact: Bool { height < 500 && !upright }
    var stackActions: Bool { accessibility && width-2*margin < 540 }
    var narrow: Bool { width - 2 * inset < 850 }
    var margin: CGFloat { inset + (upright ? 19 : compact ? (inset > 0 ? 8 : 22) : min(66, max(30, width * 0.042))) }
    var gap: CGFloat { upright ? 12 : compact ? 11 : 16 }
    var bar: CGFloat { compact ? 46 : upright ? 53 : 72 }
    var columns: Int {
        let proposed = Int((width - margin * 2 + gap) / (accessibility ? 188 : compact ? 121 : upright ? 132 : 153))
        return max(upright ? 2 : 3, min(9, proposed))
    }
    var tile: CGFloat { floor((width - margin * 2 + gap) / CGFloat(columns) - gap) }
}
private struct DeckMetricsKey: EnvironmentKey {
    static let defaultValue = DeckMetrics(width: 900, height: 650, accessibility: false)
}
extension EnvironmentValues {
    var deck: DeckMetrics {
        get { self[DeckMetricsKey.self] }
        set { self[DeckMetricsKey.self] = newValue }
    }
}

enum DeckInk {
    private static func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
    private static let night = DeckPalette.midnight
    static let base = color(night.ground)
    static let top = color(night.groundTop)
    static let inset = color(night.surfaceRaised)
    static let panel = color(night.panel)
    static let shell = color(night.text)
    static let active = color(DeckPalette.eye)
    static let ember = color(DeckPalette.ember)
    static let onAccent = base
    static let success = color(night.success)
    static let warning = color(night.warning)
    static let danger = color(night.danger)
    static let destructiveFill = color(DeckPalette.porcelain.danger)
    static let muted = color(night.textSoft)
    static let dim = color(0x96AEC4)
    static let line = shell.opacity(0.13)
    static let action = LinearGradient(colors: [active, ember], startPoint: .leading, endPoint: .trailing)
    static let spring = Animation.spring(response: 0.33, dampingFraction: 0.87)
    static let quick = Animation.spring(response: 0.24, dampingFraction: 0.88)
    static let backdrop = LinearGradient(colors: [top, base], startPoint: .top, endPoint: .bottom)
    static func time(_ minutes: Int) -> String {
        guard minutes >= 60 else { return deckText("\(max(0,minutes)) 分钟", "\(max(0,minutes)) min") }
        let tenth = (minutes % 60) / 6
        return "\(minutes/60)" + (tenth == 0 ? "" : ".\(tenth)") + deckText(" 小时", " hr")
    }
}

extension TextField where Label == Text {
    /// Keep the accessible title when giving a dark tool sheet a brighter prompt.
    init(deckTitle title: String, text: Binding<String>, axis: Axis? = nil) {
        let prompt = Text(verbatim: title).foregroundStyle(DeckInk.dim)
        if let axis {
            self.init(title, text: text, prompt: prompt, axis: axis)
        } else {
            self.init(title, text: text, prompt: prompt)
        }
    }
}

/// The same optical bounds on every navigation surface.
struct DeckMark: View {
    var decorative = true
    var body: some View {
        Image("GLaDiOSMark").renderingMode(.original).resizable()
            .interpolation(.high).scaledToFit()
            .accessibilityLabel(Text(verbatim: "GLaDiOS"))
            .accessibilityHidden(decorative)
    }
}

struct DeckWordmark: View {
    let side: CGFloat
    let size: CGFloat
    var showName = true

    var body: some View {
        HStack(spacing: 7) {
            DeckMark().frame(width: side, height: side)
            if showName {
                Text(verbatim: "GLaDiOS")
                    .font(.system(size: size, weight: .bold, design: .rounded))
                    .tracking(-0.55)
            }
        }
        .foregroundStyle(DeckInk.shell)
        .accessibilityHidden(true)
    }
}

struct DeckPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration c: Configuration) -> some View {
        c.label.opacity(c.isPressed ? 0.79 : 1)
            .scaleEffect(reduce || !c.isPressed ? 1 : 0.961)
            .animation(reduce ? nil : DeckInk.quick, value: c.isPressed)
    }
}

struct DeckIcon: View {
    let symbol: String
    let label: String
    var selected = false
    var size: CGFloat = 44
    var outlined = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.445,weight:.medium))
                .foregroundStyle(selected ? DeckInk.active : DeckInk.shell)
                .frame(width:max(44,size),height:max(44,size))
                .background(Circle().fill(.white.opacity(selected ? 0.155 : outlined ? 0.09 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .accessibilityLabel(Text(verbatim: label))
        .help(Text(verbatim:label))
        .hoverEffect(.highlight)
    }
}
struct DeckAction: View {
    enum Tone { case play, primary, subdued, danger }
    let name: String
    let symbol: String
    var tone: Tone = .primary
    var small = false
    var fill = false
    var floating = false
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        Button(action: action) {
            HStack(spacing:9) {
                Image(systemName:symbol).font(.system(size: small ? 14 : 17,weight:.semibold)).accessibilityHidden(true)
                Text(verbatim:name).font(small ? .subheadline.bold() : .headline)
                    .lineLimit(type.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.77)
                    .fixedSize(horizontal:false,vertical:true)
            }
            .padding(.vertical,type.isAccessibilitySize ? 6 : 0)
            .padding(.horizontal, small ? 15 : 22)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: small ? 44 : 48)
            .foregroundStyle(tone == .play || tone == .primary ? DeckInk.onAccent : DeckInk.shell)
            .modifier(DeckActionSurface(floating:floating, tone:tone))
            .contentShape(Capsule())
        }.buttonStyle(DeckPress()).opacity(enabled ? 1 : 0.48)
    }
}

private struct DeckActionSurface: ViewModifier {
    let floating: Bool
    let tone: DeckAction.Tone
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        // Keep the primary ink legible regardless of the artwork behind it.
        if #available(iOS 26.0,*), floating, tone == .subdued, !solid, contrast == .standard {
            content.glassEffect(.regular.interactive(),in:.capsule)
        } else {
            content.background {
                let shape = Capsule()
                switch tone {
                case .play: shape.fill(DeckInk.action)
                case .primary: shape.fill(DeckInk.active)
                case .subdued: shape.fill(solid || contrast == .increased ? DeckInk.inset : .white.opacity(0.118))
                case .danger: shape.fill(DeckInk.destructiveFill)
                }
            }
        }
    }
}

struct DeckHeading: View {
    let text: String
    var count: Int?
    @Environment(\.deck) private var layout
    var body: some View {
        HStack(spacing: 9) {
            Text(verbatim: text).font(layout.compact ? .headline : .title3.weight(.bold))
                .foregroundStyle(DeckInk.shell).lineLimit(layout.accessibility ? nil : 1)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if let count { Text("\(count)").font(.subheadline.monospacedDigit()).foregroundStyle(DeckInk.muted) }
            Spacer(minLength:4)
        }
    }
}

/// Library scopes and store categories share the orange selection. The
/// porcelain selection in DeckHeader remains the current navigation tab.
struct DeckFilterLabel: View {
    let title: String
    let selected: Bool
    let inset: CGFloat
    @Environment(\.deck) private var layout

    var body: some View {
        Text(verbatim: title)
            .font(.subheadline.weight(selected ? .bold : .medium))
            .lineLimit(1)
            .foregroundStyle(selected ? DeckInk.onAccent : DeckInk.shell.opacity(0.87))
            .padding(.horizontal, inset)
            .padding(.vertical, layout.accessibility ? 5 : 0)
            .frame(minHeight: 36)
            .background(selected ? DeckInk.active : DeckInk.shell.opacity(0.085), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

struct DeckBlank: View {
    let title: String
    let note: String
    let symbol: String
    var symbolInk = DeckInk.active
    var secondaryInk = DeckInk.muted
    var compact = false
    var body: some View {
        VStack(spacing:compact ? 6 : 10) {
            if !compact {
                Image(systemName:symbol).font(.system(size:38,weight:.light)).foregroundStyle(symbolInk).accessibilityHidden(true)
                    .padding(.bottom,6)
            }
            Text(verbatim:title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim:note).font(.callout).foregroundStyle(secondaryInk)
                .multilineTextAlignment(.center).frame(maxWidth:430)
        }.padding(.horizontal,compact ? 0 : 20).frame(maxWidth:.infinity)
    }
}

#if !IDECK_MAC_LAB
extension DeckInk {
    static func since(_ date: Date, now: Date = Date()) -> String {
        guard DeckDateLabels.canDisplay(date), DeckDateLabels.canDisplay(now) else { return "—" }
        let elapsed = max(0, now.timeIntervalSince(date))
        guard elapsed < 86400 * 30 else {
            let dates = DeckDateLabels.interface(fallback: DeckDateLabels.simplifiedChinese)
            return dates.record(date, includeTime: false)
        }
        let secs = Int(elapsed)
        if secs < 60 { return deckText("刚刚", "Just now") }
        if secs < 3600 { return deckText("\(secs / 60) 分钟前", "\(secs / 60) min ago") }
        if secs < 86400 { return deckText("\(secs / 3600) 小时前", "\(secs / 3600) hr ago") }
        return deckText("\(secs / 86400) 天前", "\(secs / 86400) d ago")
    }
}

// BCDFormat rounds to milliseconds. These labels truncate even just before midnight.
private extension Date {
    var wholeSecond: Date { Date(timeIntervalSinceReferenceDate: timeIntervalSinceReferenceDate.rounded(.down)) }
}

extension DeckDateLabels {
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    func record(_ date: Date, includeTime: Bool = true) -> String {
        let instant = date.wholeSecond
        guard Self.canDisplay(instant) else { return "—" }
        let c = BCDFormat.civil(instant)
        let suffix = includeTime ? (language.languageCode == "en" ? " at " : " ") + clock(c.hour, c.minute) : ""
        switch language.languageCode {
        case "zh": return BCDFormat.fullDate(instant) + suffix
        case "en":
            let month = Self.months[c.month - 1]
            // English variants inheriting the world (001) pattern put the day first.
            if language.parent?.region == nil && region != "001" {
                return "\(month) \(c.day), \(c.year)" + suffix
            }
            return "\(c.day) \(month) \(c.year)" + suffix
        default: return "\(c.year)-\(two(c.month))-\(two(c.day))" + suffix
        }
    }

    func finished(_ date: Date, in zone: TimeZone) -> String {
        let instant = date.wholeSecond
        guard Self.canDisplay(instant) else { return "—" }
        // SwiftUI supplies the display zone. Apply its offset at the event only once.
        let local = instant.addingTimeInterval(Double(zone.secondsFromGMT(for: instant)))
        guard Self.canDisplay(local) else { return "—" }
        let c = BCDFormat.civil(local, utc: true)
        return clock(c.hour, c.minute, completion: true)
    }
}

extension BCDGame {
    var deckState: String {
        switch state {
        case .ready: isWindowsDesktop ? deckText("桌面", "Desktop") : deckText("已安装", "Installed")
        case .queued: deckText("等待下载", "Queued")
        case .notInstalled: deckText("未安装", "Not Installed")
        case .downloading(let n): deckText("下载中 \(Int(min(1,max(0,n))*100))%", "Downloading \(Int(min(1,max(0,n))*100))%")
        case .installing: deckText("正在安装", "Installing")
        case .updateAvailable: deckText("有更新", "Update Available")
        case .broken: deckText("需修复", "Repair Needed")
        }
    }
    var deckStatusSymbol: String {
        switch state {
        case .ready: "checkmark.circle.fill"
        case .queued: "clock"
        case .notInstalled: "arrow.down.to.line"
        case .downloading, .installing: "arrow.down.circle.fill"
        case .updateAvailable: "arrow.triangle.2.circlepath"
        case .broken: "exclamationmark.triangle.fill"
        }
    }
    var deckStatusColor: Color {
        switch state {
        case .ready: DeckInk.success
        case .broken: DeckInk.warning
        case .notInstalled: DeckInk.muted
        default: DeckInk.active
        }
    }
}

#endif

/// Glass belongs to the controls above the content. A card or a scrolling
/// thumbnail never owns a blur. Respect both higher contrast and Reduce Transparency.
private struct DeckControlGroup: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        if #available(iOS 26.0,*), !solid, contrast == .standard {
            content.glassEffect(.regular,in:.capsule)
        } else {
            content.background(DeckInk.inset,in:Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(contrast == .increased ? 0.5 : 0.14)))
        }
    }
}
extension View {
    func deckControlGroup() -> some View { modifier(DeckControlGroup()) }

    /// A light options panel can present dark game tools. Set both the
    /// UIKit presentation and the SwiftUI environment so navigation, lists
    /// and the software keyboard agree on the colors of the same sheet.
    func deckDarkPresentation() -> some View {
        environment(\.colorScheme, .dark).preferredColorScheme(.dark)
    }

    /// A prefilled file name needs a label even when the placeholder is hidden.
    func deckFileLabel(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(.subheadline.weight(.medium))
                .foregroundStyle(DeckInk.muted).accessibilityHidden(true)
            self.textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text(verbatim: title))
        }
    }

    func deckToolList() -> some View {
        scrollContentBackground(.hidden)
            .background(DeckInk.base)
            .toolbarBackground(DeckInk.base, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .tint(DeckInk.active)
            .deckDarkPresentation()
    }
}
