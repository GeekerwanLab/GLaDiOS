import Combine
import SwiftUI
import UIKit

struct DeckHeader: View {
    @Environment(DeckNavigation.self) private var nav
    @Environment(DeckHub.self) private var hub
    @Environment(\.deck) private var m
    @EnvironmentObject private var focus: BCDFocus

    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var tabsWidth: CGFloat = 0

    var body: some View {
        let width = m.width - 2*m.margin
        let showSystem = width >= 990 && !m.accessibility && !m.compact
        HStack(spacing: m.compact ? 4 : m.upright ? 5 : 9) {
            DeckWordmark(side: m.compact ? 27 : 32, size: m.upright ? 20 : 22,
                         showName: !m.narrow || m.upright)
                .frame(minHeight: 44)
            Spacer(minLength:6)
            HStack(spacing:7) {
                if showSystem {
                    DeckSystem()
                    Divider().frame(height:21).padding(.horizontal,3)
                }
                HStack(spacing:m.compact ? 0 : 2) {
                    let side: CGFloat = 44
                    DeckIcon(symbol:"magnifyingglass",label:nav.tab == .store ? deckText("搜索商店", "Search Store") : nav.tab == .library && nav.search ? deckText("结束搜索", "End Search") : deckText("搜索游戏库", "Search Library"),selected:nav.tab == .library && nav.search,size:side) {
                        nav.find(hub)
                    }.bcdFocusable("deck.header.search",cornerRadius:side/2) { nav.find(hub) }
                        .accessibilityIdentifier("deck.search")
                    DeckIcon(symbol:"slider.horizontal.3",label:deckText("快速访问", "Quick Access"),size:side) { nav.quick=true }
                        .bcdFocusable("deck.header.quick",cornerRadius:side/2) { nav.quick=true }
                        .accessibilityIdentifier("deck.quick")
                    DeckIcon(symbol:"gearshape",label:deckText("设置", "Settings"),size:side) { nav.open() }
                        .bcdFocusable("deck.header.settings",cornerRadius:side/2) { nav.open() }
                        .accessibilityIdentifier("deck.settings")
                }.padding(.horizontal,3)
                .accessibilityHidden(nav.coversShell || focus.layerOpen)
                .deckControlGroup()
            }
            // Leave the centered tabs and their controller hints unobstructed.
            .frame(width: showSystem ? max(0, (width - tabsWidth) / 2 - 8) : nil, alignment: .trailing)
        }
        .padding(.horizontal,m.margin)
        .overlay {
            if !m.upright {
                DeckTabs(footer:false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabsWidth = $0 }
            }
        }
        .frame(height:m.bar)
        .padding(.top,m.safeTop)
        .background {
            if nav.tab == .home && nav.scrolledHome && !solid && contrast == .standard {
                Rectangle()
                    .fill(.regularMaterial)
                    .overlay(DeckInk.top.opacity(0.74))
                    .mask(LinearGradient(stops:[.init(color:.black,location:0.71),.init(color:.clear,location:1)],
                                         startPoint:.top,endPoint:.bottom))
                    .padding(.bottom,-22).ignoresSafeArea(edges:.top)
                    .allowsHitTesting(false)
            } else if nav.tab == .home && !solid && contrast == .standard {
                // Keep the hero visible behind the controls. No full-window blur.
                LinearGradient(colors:[DeckInk.base.opacity(0.78),DeckInk.base.opacity(0.53),.clear],
                    startPoint:.top,endPoint:.bottom)
                    .padding(.bottom,-20).ignoresSafeArea(edges:.top)
                    .allowsHitTesting(false)
            } else if solid || contrast == .increased {
                DeckInk.top.ignoresSafeArea(edges:.top)
            }
        }
    }
}

struct DeckTabs: View {
    let footer: Bool
    @Environment(DeckNavigation.self) private var nav
    @Environment(\.deck) private var m
    @EnvironmentObject private var focus: BCDFocus
    @EnvironmentObject private var store: BCDStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var wide:Bool { m.width-2*m.margin >= 785 && !m.compact }
    private var shoulders:Bool { m.width-2*m.margin >= 1090 || ((m.width-2*m.margin) >= 875 && (m.width-2*m.margin) < 990) }
    @Namespace private var current

    var body: some View {
        HStack(spacing:footer ? 1 : 2) {
            if !footer && focus.controllerActive && shoulders { shoulder("LB") }
            ForEach(DeckNavigation.tabs) { tab in
                let selected = nav.mainTab == tab
                let close = !wide && !footer
                let layout=footer ? AnyLayout(VStackLayout(spacing:3)) : AnyLayout(HStackLayout(spacing:6))
                Button { nav.tab=tab } label: {
                    layout {
                        if footer || !close {
                            Image(systemName: tab.deckIcon)
                                .symbolVariant(selected ? .fill : .none)
                                .font(.system(size:footer ? 17 : 15,weight:.medium))
                                .overlay(alignment:.topTrailing) {
                                    if tab == .downloads && !store.downloads.isEmpty {
                                        Circle().fill(DeckInk.active).overlay(Circle().stroke(DeckInk.base,lineWidth:1))
                                            .frame(width:8,height:8).offset(x:5,y:-3)
                                    }
                                }
                        }
                        Text(verbatim:tab.deckTitle)
                            .font(.system(size:footer ? 13 : m.narrow ? 15 : 16, weight:selected ? .bold : .medium))
                            .lineLimit(1).fixedSize()
                    }
                    .padding(.horizontal,footer ? 4 : close ? (m.width-2*m.margin<545 ? 7 : 11) : 15)
                    .frame(maxWidth:footer ? .infinity : nil,minHeight:footer ? 50 : 44)
                    .foregroundStyle(selected ? DeckInk.base : DeckInk.shell)
                    .contentShape(Rectangle())
                    .background {
                        if selected {
                            Capsule()
                                .fill(DeckInk.shell)
                                .matchedGeometryEffect(id:"deck.route",in:current)
                        }
                    }
                }
                .bcdFocusable("deck.header.tab."+tab.rawValue,cornerRadius:21) { nav.tab=tab }
                .accessibilityIdentifier("tab."+tab.rawValue)
                .accessibilityLabel(Text(verbatim:tab.deckTitle))
                .accessibilityValue(Text(verbatim:tab == .downloads && !store.downloads.isEmpty ? deckText("\(store.downloads.count) 项任务", "Tasks · \(store.downloads.count)") : ""))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .buttonStyle(DeckPress())
            }
            if !footer && focus.controllerActive && shoulders { shoulder("RB") }
        }
        .padding(m.compact ? 3 : 4)
        .accessibilityHidden(nav.coversShell || focus.layerOpen)
        .deckControlGroup()
        .animation(reduce ? nil : DeckInk.spring,value:nav.tab)
    }
    private func shoulder(_ key: String) -> some View {
        Text(verbatim:key).font(.caption2.bold()).foregroundStyle(DeckInk.muted)
            .padding(.horizontal,5).padding(.vertical,2)
            .overlay(RoundedRectangle(cornerRadius:4).stroke(DeckInk.dim,lineWidth:1))
    }
}

/// Keep status updates local to the header. The existing minute tick also
/// catches delayed battery notifications without running another timer.
private struct DeckSystem: View {
    @EnvironmentObject private var store: BCDStore
    @Environment(\.scenePhase) private var phase
    @State private var battery: DeckBattery?
    @State private var visible = false
    @State private var ownsBattery = false
    @State private var low = ProcessInfo.processInfo.isLowPowerModeEnabled

    private static let powerChanges = Publishers.Merge3(
        NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification),
        NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification),
        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
    ).receive(on: DispatchQueue.main)

    @ViewBuilder private var controller: some View {
        if store.system.controllerName != nil {
            Image(systemName: "gamecontroller.fill")
        }
    }

    @ViewBuilder private var readout: some View {
        if let battery {
            HStack(spacing: 4) {
                icon(battery)
                Text(verbatim: battery.caption).monospacedDigit()
            }
            .foregroundStyle(low ? DeckInk.warning : DeckInk.muted)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: battery.accessibilityLabel()))
            .accessibilityIdentifier("deck.battery")
            #if IDECK_PREVIEW
            .onTapGesture { DeckFixtures.advanceBattery() }
            #endif
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { tick in
            let clock = Text(tick.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                .font(.system(size: 15, weight: .medium, design: .rounded)).monospacedDigit()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    controller
                    readout
                    clock
                }.fixedSize()
                VStack(spacing: 3) {
                    readout
                    HStack(spacing: 6) {
                        controller
                        clock
                    }
                }.fixedSize()
            }
            .onChange(of: tick.date) { sync() }
        }.font(.system(size:15,weight:.medium)).foregroundStyle(.white.opacity(0.85))
        .lineLimit(1)
        .onAppear {
            visible = true
            sync()
        }
        .onDisappear {
            visible = false
            stopMonitoring()
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { sync() }
            if phase == .background { stopMonitoring() }
        }
        .onReceive(Self.powerChanges) { _ in sync() }
    }

    private func sync() {
        guard visible, phase == .active else { return }
        let device = UIDevice.current
        // The in-game HUD can turn off this process-wide switch on exit.
        if !device.isBatteryMonitoringEnabled {
            ownsBattery = true
            device.isBatteryMonitoringEnabled = true
        }
        var level = device.batteryLevel
        var state = device.batteryState
        #if IDECK_PREVIEW
        if let sample = DeckFixtures.battery { (level, state) = sample }
        #endif
        let power: DeckBattery.State = switch state {
        case .unplugged: .unplugged
        case .charging: .charging
        case .full: .full
        default: .unknown
        }
        battery = DeckBattery(level: level, state: power)
        low = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func stopMonitoring() {
        guard ownsBattery else { return }
        ownsBattery = false
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    // A fixed full-battery bolt would contradict a low reading while charging.
    private func icon(_ reading: DeckBattery) -> some View {
        HStack(spacing: 1) {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(lineWidth: 1.5)
                .frame(width: 26, height: 14)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .frame(width: 21 * CGFloat(reading.percent) / 100, height: 9)
                        .padding(.leading, 2.5)
                }
                .overlay {
                    if reading.state == .charging || reading.state == .full {
                        Image(systemName: reading.state == .charging ? "bolt.fill" : "powerplug.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(low ? DeckInk.warning : DeckInk.success)
                            .padding(1)
                            .background(DeckInk.base, in: Capsule())
                    }
                }
            Capsule().frame(width: 2, height: 5)
        }
    }
}
