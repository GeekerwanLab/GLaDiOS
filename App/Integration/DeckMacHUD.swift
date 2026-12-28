// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW || DECK_MAC_PREVIEW
import SwiftUI
import QuartzCore

/// The same layout, text, warning colours and placement rules as the
/// Windows HUD. There are no Wine counters in this session.
@MainActor final class DeckMacHUD {
    let feed = BCDHUDFeed()
    private weak var layout: DeckMacLayout?
    private let session: DeckMacSessionInfo?
    private var active = false
    private var timer: Timer?
    private weak var measured: CAMetalLayer?
    private var source: DeckMacFrameSource?
    #if !IDECK_PREVIEW
    private var cpu: CPUMeter?
    #endif
    private var frames: [BCDFrameSample] = []
    private var lastFrame: Double?
    private var obstacles: [CGRect] = []
    private static let choices = [BCDHUDLayout.off] + BCDHUDLayout.presets

    init(layout: DeckMacLayout, session: DeckMacSessionInfo?) {
        self.layout = layout
        self.session = session
        feed.avoid = { [weak self] _ in self?.obstacles ?? [] }
        feed.picture = { [weak layout] in layout?.touch.target?.frame ?? .zero }
        feed.moved = { [weak self] place, screen in
            guard let self, let session = self.session else { return }
            session.setup.set(place, for: screen)
            session.saveHUD()
            self.feed.places = session.setup.places
        }
        feed.finishedMoving = { [weak self] in self?.finishMoving() }
    }

    var sections: [BCDMenuSection] {
        guard let session else { return [] }
        let current = session.setup.layout
        let modes = Self.choices.map { BCDChoice(id: $0.rawValue, title: $0 == .off ? deckText("关", "Off") : $0.title) }
        let guide = deckText("1 帧率 · 2 概览 · 3 帧时间 · 4 详细。无可用的呈现时间时，帧率显示为横线。",
                             "1 FPS · 2 Overview · 3 Frame Time · 4 Details. A dash means frame timing is unavailable.")
        var rows = [BCDMenuRow(id: "hud", title: deckText("性能浮窗", "Performance HUD"), detail: guide,
                               symbol: "speedometer", kind: .choice(modes, selected: current.rawValue))]
        if current.shown {
            rows.append(.init(id: "moveHUD", title: deckText("移动性能浮窗", "Move Performance HUD"), symbol: "arrow.up.and.down.and.arrow.left.and.right",
                              kind: .action()))
        }
        let size = session.mode.replacingOccurrences(of: "x", with: " × ")
        return [.init(id: "performance", rows: rows),
                .init(id: "mode", rows: [.init(id: "display", title: deckText("Mac 桌面 · \(size)", "Mac Desktop · \(size)"),
                    detail: deckText("游戏内部渲染分辨率由游戏设置决定。", "Change the rendering resolution in the game’s own settings."), symbol: "display", kind: .note(.soft))])]
    }

    func choose(_ mode: BCDHUDLayout) {
        guard let session, Self.choices.contains(mode) else { return }
        session.setup.layout = mode
        session.saveHUD()
        refresh()
    }

    func beginMoving() {
        guard feed.plan != nil, let layout else { return }
        layout.movingHUD = true
        layout.syncInput()
        feed.editing = true
    }

    func finishMoving() {
        feed.editing = false
        layout?.movingHUD = false
        layout?.syncInput()
    }

    func suspend() {
        active = false
        resetMeter()
        timer?.invalidate()
        timer = nil
    }

    func resume() {
        active = true
        refresh()
    }

    private func resetMeter() {
        #if !IDECK_PREVIEW
        cpu = nil
        #endif
        source?.stop()
        source = nil
        measured = nil
        frames.removeAll(keepingCapacity: false)
        lastFrame = nil
    }

    private func refresh() {
        guard active, let session, session.setup.layout.shown else {
            timer?.invalidate()
            timer = nil
            resetMeter()
            feed.plan = nil
            return
        }
        feed.places = session.setup.places
        feed.shapeKey = session.setup.layout.rawValue
        update()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.update()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // Only descend inside the guest view. Counting the SwiftUI menu, the
    // keyboard or a display link would incorrectly report the panel's Hz.
    private func gameLayer(_ root: CALayer) -> CAMetalLayer? {
        guard !root.isHidden, root.opacity > 0 else { return nil }
        var best = root as? CAMetalLayer
        for child in root.sublayers ?? [] {
            guard let candidate = gameLayer(child) else { continue }
            let size = candidate.drawableSize, old = best?.drawableSize ?? .zero
            if size.width * size.height > old.width * old.height { best = candidate }
        }
        return best
    }

    private func update() {
        guard let session, let layout, let view = layout.touch.target, view.window?.isKeyWindow == true else { return }
        let layer = gameLayer(view.layer)
        if layer !== measured || (layer == nil && source != nil) {
            resetMeter()
            if let layer, let type = NSClassFromString("DeckMacFrameClock") as? DeckMacFrameSource.Type {
                source = type.source(for: layer)
                measured = layer
            }
        }
        let now = CACurrentMediaTime()
        for time in (source?.drain() ?? []).map(\.doubleValue).sorted() {
            if let lastFrame {
                guard time > lastFrame else { continue }
                frames.append(BCDFrameSample(t: time, dt: time - lastFrame))
            }
            lastFrame = time
        }
        if let first = frames.firstIndex(where: { $0.t >= now - 60 }) {
            if first > 0 { frames.removeFirst(first) }
        } else { frames.removeAll(keepingCapacity: true) }

        let mode = session.setup.layout
        var data = BCDHUDData()
        data.fps = BCDFrameMath.fps(frames, now: now)
        data.frameMs = BCDFrameMath.averageMs(frames, now: now)
        if mode == .tune || mode == .report {
            let lows = BCDFrameMath.lowsSummary(frames, now: now)
            data.low1 = lows.low1
            data.low01 = lows.low01
            data.worstMs = lows.worst
            data.stutters = lows.stutters
            data.graph = BCDFrameMath.graph(frames, now: now, count: mode == .tune ? 60 : 120)
        }
        if let size = layer?.drawableSize, size.width > 0, size.height > 0 {
            data.api = "Metal"
            data.renderSize = "\(Int(size.width))×\(Int(size.height))"
        }
        data.playSeconds = Int(max(0, ProcessInfo.processInfo.systemUptime - session.started))
        data.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        #if !IDECK_PREVIEW
        data.thermal = BCDHUDLive.thermalLevel(ProcessInfo.processInfo.thermalState)
        if session.setup.needs.contains(.cpu) {
            if cpu == nil { cpu = CPUMeter() }
            if let sample = cpu?.sample() {
                data.cpuTotal = sample.total
                data.cpuTop = sample.top
            }
        } else { cpu = nil }
        if let memory = BCDHUDLive.memory() {
            data.footprintMB = memory.footprintMB
            data.peakMB = memory.peakMB
            data.compressedMB = memory.compressedMB
            if memory.availableMB > 0 { data.limitMB = memory.footprintMB + memory.availableMB }
        }
        #endif
        var avoid = layout.visible ? DeckPlayLayout.controls(layout.items, scale: layout.scale,
                                                               area: .init(origin: .zero, size: layout.area)) : []
        if !layout.bar.isEmpty { avoid.append(layout.bar) }
        if avoid != obstacles {
            obstacles = avoid
            feed.layoutRevision &+= 1
        }
        let plan = BCDHUDRows.plan(layout: mode, custom: session.setup.custom, data: data,
                                   width: feed.available, roomy: feed.roomy)
        if feed.plan != plan { feed.plan = plan }
    }
}
#endif
