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
    private let spatial = DeckMacSpatial()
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
        let requested = DeckMacFX.enabled(for: session.id)
        let fx = BCDMenuRow(id: "deckMacSpatial", title: DeckMacSpatial.title,
                            detail: spatial.detail(requested: requested), symbol: "sparkles",
                            kind: .toggle(requested), enabled: requested || DeckMacSpatial.available)
        let size = session.mode.replacingOccurrences(of: "x", with: " × ")
        return [.init(id: "spatial", rows: [fx]),
                .init(id: "performance", rows: rows),
                .init(id: "mode", rows: [.init(id: "display", title: deckText("Mac 桌面 · \(size)", "Mac Desktop · \(size)"),
                    detail: deckText("游戏内部渲染分辨率由游戏设置决定。", "Change the rendering resolution in the game’s own settings."), symbol: "display", kind: .note(.soft))])]
    }

    func chooseSpatial(_ enabled: Bool) {
        guard let session, !enabled || DeckMacSpatial.available else { return }
        DeckMacFX.setEnabled(enabled, for: session.id)
        refresh()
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
        spatial.stop()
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
        let measure = active && session?.setup.layout.shown == true
        let upscale = active && DeckMacSpatial.available && (session.map { DeckMacFX.enabled(for: $0.id) } ?? false)
        if !upscale { spatial.stop() }
        if !measure {
            resetMeter()
            feed.plan = nil
        }
        guard let session, measure || upscale else {
            timer?.invalidate()
            timer = nil
            return
        }
        if measure {
            feed.places = session.setup.places
            feed.shapeKey = session.setup.layout.rawValue
        }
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
        // Never select our own output layer or count its frames twice.
        guard root.name != "GLaDiOS.mac.spatial.output" else { return nil }
        var best = root as? CAMetalLayer
        for child in root.sublayers ?? [] {
            guard let candidate = gameLayer(child) else { continue }
            let size = candidate.drawableSize, old = best?.drawableSize ?? .zero
            if size.width * size.height > old.width * old.height { best = candidate }
        }
        return best
    }

    // At 120 Hz we need just the slowest 37 intervals for the 1% low
    // and 8 for the 0.1% low. Keep that tail in a small min-heap, so
    // the root gives the same nearest rank as BCDFrameMath.lowsSummary.
    private static func lowFPS(_ frames: ArraySlice<BCDFrameSample>, oneIn n: Int) -> Double? {
        guard frames.count >= n else { return nil }
        // count - ceil(count * (1 - 1/n)) + 1, including ties.
        var tail = [Double](repeating: 0, count: frames.count / n + 1)
        // Visit every eighth interval first to avoid replacing the root
        // on nearly every step of a long ramp in frame times.
        let step = 8
        for offset in 0..<step {
            for i in stride(from: frames.startIndex + offset, to: frames.endIndex, by: step) {
                let dt = frames[i].dt
                guard dt > tail[0] else { continue }
                var parent = 0
                while parent < tail.count / 2 {
                    var child = 2 * parent + 1
                    if child + 1 < tail.count, tail[child + 1] < tail[child] { child += 1 }
                    if tail[child] >= dt { break }
                    tail[parent] = tail[child]
                    parent = child
                }
                tail[parent] = dt
            }
        }
        return tail[0] > 0 ? 1 / tail[0] : nil
    }

    // Read the ordered history once, from newest to oldest. A missing
    // column after the first sample represents a 250 ms stall.
    private static func graph(_ frames: [BCDFrameSample], now: Double, count: Int) -> [Float] {
        guard let first = frames.first else { return [] }
        let start = now - Double(count) * 0.25
        var result = [Float](repeating: 0, count: count)
        var end = frames.endIndex
        for column in result.indices.reversed() {
            let lower = Double(column) * 0.25
            let previous = end
            var peak = 0.0
            while end > 0, frames[end - 1].t - start >= lower {
                end -= 1
                peak = max(peak, frames[end].dt)
            }
            if end != previous { result[column] = Float(peak * 1000) }
            else if start + Double(column + 1) * 0.25 > first.t { result[column] = 250 }
        }
        return result
    }

    private func appendFrames(_ batch: UnsafeMutableBufferPointer<Double>) {
        var times = batch
        times.sort()
        for time in times {
            if let lastFrame {
                guard time > lastFrame else { continue }
                frames.append(BCDFrameSample(t: time, dt: time - lastFrame))
            }
            lastFrame = time
        }
    }

    private func update() {
        guard let session, let layout, let view = layout.touch.target, let window = view.window, window.isKeyWindow else {
            spatial.stop()
            return
        }
        let layer = gameLayer(view.layer)
        if DeckMacFX.enabled(for: session.id) && DeckMacSpatial.available {
            let previous = spatial.state
            spatial.update(layer: layer, window: window)
            if spatial.state != previous { layout.menu?.changed() }
        }
        guard session.setup.layout.shown else { return }
        if layer !== measured || (layer == nil && source != nil) {
            resetMeter()
            if let layer, let type = NSClassFromString("DeckMacFrameClock") as? DeckMacFrameSource.Type {
                source = type.source(for: layer)
                measured = layer
            }
        }
        let now = CACurrentMediaTime()
        if let drain = source?.drainTimes {
            drain { times, count in
                self.appendFrames(UnsafeMutableBufferPointer(start: times, count: count))
            }
        } else if let source {
            var times = source.drain().map(\.doubleValue)
            times.withUnsafeMutableBufferPointer { self.appendFrames($0) }
        }
        if let first = frames.firstIndex(where: { $0.t >= now - 60 }) {
            if first > 0 { frames.removeFirst(first) }
        } else {
            // No presentation for a minute. Release the old storage, but
            // keep lastFrame so the next interval still includes the stall.
            frames.removeAll()
        }

        let mode = session.setup.layout
        var data = BCDHUDData()
        data.fps = BCDFrameMath.fps(frames, now: now)
        data.frameMs = BCDFrameMath.averageMs(frames, now: now)
        if mode == .tune || mode == .report {
            // These presets never show stutters or the worst frame. Select only
            // the percentiles they draw instead of sorting a minute of samples.
            data.low1 = Self.lowFPS(frames.trailing { $0.t >= now - 30 }, oneIn: 100)
            if mode == .report {
                data.low01 = Self.lowFPS(frames[...], oneIn: 1000)
            }
            data.graph = Self.graph(frames, now: now, count: mode == .tune ? 60 : 120)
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
