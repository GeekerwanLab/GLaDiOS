// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import UIKit
import QuartzCore

/// The saved request and the state of the current surface are independent.
/// A game can change its Metal layer, format or size after a splash screen.
@MainActor final class DeckMacSpatial {
    #if IDECK_PREVIEW
    static let available = true
    #else
    static var available: Bool { BCDLocalFXLive.capability.spatial }
    #endif
    static var title: String { deckText("MetalFX 空域超分", "MetalFX Spatial Upscaling") }
    static var guide: String {
        deckText("将较低分辨率的游戏画面放大至显示区域，最大 2 倍。可在游戏菜单的「显示」中切换。",
                 "Upscale a lower-resolution game image by up to 2× to fit the display. Change this in the in-game Display menu.")
    }
    static var unsupported: String {
        deckText("此设备不支持 MetalFX 空域超分。", "This device doesn’t support MetalFX Spatial Upscaling.")
    }

    enum State: Equatable {
        case waiting, fullSize, unavailable(Int), presenting(DeckMacFX)
    }
    private(set) var state = State.waiting

    func detail(requested: Bool) -> String {
        guard Self.available else { return Self.unsupported }
        guard requested else { return Self.guide }
        switch state {
        case .waiting:
            return deckText("等待游戏输出可放大的 Metal 画面。", "Waiting for a Metal frame to upscale.")
        case .fullSize:
            return deckText("当前分辨率已达显示上限。请尝试调低游戏内分辨率。",
                            "Already at display resolution. Lower the in-game resolution to upscale.")
        case .unavailable:
            return deckText("当前画面不支持超分，已保留原画面。切换游戏内分辨率后可重试。",
                            "Upscaling is unavailable for this surface. Showing the original image. Try another in-game resolution.")
        case .presenting(let plan):
            let sizes = "\(Int(plan.input.width)) × \(Int(plan.input.height)) → \(Int(plan.output.width)) × \(Int(plan.output.height))"
            return deckText("生效中 · \(sizes)", "Active · \(sizes)")
        }
    }

    #if !IDECK_PREVIEW || DECK_MAC_PREVIEW
    private weak var layer: CAMetalLayer?
    private var source: DeckMacSpatialSource?
    private var plan: DeckMacFX?
    private var format: UInt = 0
    private var bounds = CGRect.zero

    func stop() {
        source?.stop()
        source = nil
        layer = nil
        plan = nil
        state = .waiting
    }

    func update(layer input: CAMetalLayer?, window: UIWindow) {
        guard let input, input.device != nil, let screen = window.windowScene?.screen,
              input.drawableSize.width > 0, input.drawableSize.height > 0 else {
            stop()
            return
        }
        let area = input.convert(input.bounds, to: window.layer).intersection(window.bounds)
        guard !area.isEmpty else { stop(); return }
        let pixels = CGSize(width: (area.width * screen.nativeScale).rounded(),
                            height: (area.height * screen.nativeScale).rounded())
        guard let desired = DeckMacFX(input: input.drawableSize, viewport: pixels) else {
            if state == .fullSize { return }
            stop()
            state = .fullSize
            #if !IDECK_PREVIEW
            LogStore.shared.log("[mac] MetalFX original size=\(input.drawableSize) viewport=\(pixels)")
            #endif
            return
        }
        let now = CACurrentMediaTime()
        if input !== layer || desired != plan || format != input.pixelFormat.rawValue || input.bounds != bounds {
            stop()
            layer = input
            plan = desired
            format = input.pixelFormat.rawValue
            bounds = input.bounds
            let type = NSClassFromString("DeckMacSpatialPresenter") as? DeckMacSpatialSource.Type
            source = type?.source(for: input, output: desired.output)
            #if !IDECK_PREVIEW
            LogStore.shared.log("[mac] MetalFX input=\(Int(desired.input.width))x\(Int(desired.input.height)) output=\(Int(desired.output.width))x\(Int(desired.output.height)) format=\(format)")
            #endif
            if source == nil { fallback(-1) }
        }
        guard let source else { return }
        if source.failure != 0 { fallback(source.failure); return }
        if source.refresh(at: now) {
            if state != .presenting(desired) {
                state = .presenting(desired)
                #if !IDECK_PREVIEW
                LogStore.shared.log("[mac] MetalFX presented=\(source.presentedFrames)")
                #endif
            }
        } else {
            state = .waiting
        }
    }

    private func fallback(_ code: Int) {
        source?.stop()
        source = nil
        state = .unavailable(code)
        #if !IDECK_PREVIEW
        LogStore.shared.log("[mac] MetalFX original surface reason=\(code)")
        #endif
    }
    #endif
}
