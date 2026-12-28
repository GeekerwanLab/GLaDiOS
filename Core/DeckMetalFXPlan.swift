// Per-title, session-only geometry. No UIKit and no dependency on a device model.
import Foundation

enum BCDLocalFX {
    static let key = "bcd-fx-mode", source = "bcd-fx-source"
    static let input = "bcd-fx-input", temporal = "bcd-fx-temporal", spatial = "bcd-fx-spatial"
    static let settings: Set<String> = [key, source, input, temporal, spatial]
    static var presets: [(String, String, Double, Double)] { [
        ("cool", deckText("省电", "Power Saver"), 2, 2),
        ("speed", deckText("性能", "Performance"), 1.5, 2),
        ("balanced", deckText("均衡", "Balanced"), 1.5, 1.6),
        ("quality", deckText("画质", "Quality"), 1.5, 1.25),
        ("temporal", deckText("仅时域", "Temporal Only"), 1.5, 1)
    ] }
    struct Size: Equatable, CustomStringConvertible {
        let w: Int, h: Int
        init(_ w: Int,_ h: Int) { self.w = w; self.h = h }
        var description: String { "\(w)×\(h)" }
        var dimensions: String { "\(w)x\(h)" }
        var ratio: Double { Double(w) / Double(h) }
        func scale(_ n: Double) -> Size { Size(even(Double(w)*n), even(Double(h)*n)) }
        static func parse(_ raw: String) -> Size? {
            let s = clean(raw).lowercased().replacingOccurrences(of: "×", with: "x")
            let a = s.split(separator:"x",omittingEmptySubsequences:false)
            guard a.count == 2, let x = Int(a[0]), let y = Int(a[1]), (2...8192).contains(x), (2...8192).contains(y) else { return nil }
            return Size(x,y)
        }
    }
    enum Issue: Error, Equatable {
        case dimensions, ratio, scale, fit, limits, mode
        var message: String {
            switch self {
            case .dimensions: return deckText("请输入偶数宽高，例如 960×626。留空可按屏幕自动计算。", "Enter even dimensions such as 960×626. Leave blank to match the screen automatically.")
            case .ratio: return deckText("渲染宽高比与游戏不符。请按原比例输入，或留空自动计算。",
                    "The aspect ratio doesn’t match the game. Use the original ratio or leave blank to calculate automatically.")
            case .scale: return deckText("倍率范围为 1.00 到 2.00。留空代表自动。", "Scale must be between 1.00 and 2.00. Leave blank for automatic scaling.")
            case .fit: return deckText("三项数值无法匹配屏幕。清空一项倍率后会自动计算。", "These values don’t match the screen. Clear one scale factor to calculate it automatically.")
            case .limits: return deckText("目标尺寸超出范围。请调整渲染分辨率或倍率。", "Target size is out of range. Adjust the render resolution or scale.")
            case .mode: return deckText("未知的超分模式。请重新选择档位。", "Unknown upscaling mode. Select a preset again.")
            }
        }
    }
    struct Plan: Equatable {
        let render: Size, middle: Size, output: Size
        var t: Double { Double(middle.w) / Double(render.w) }
        var s: Double { Double(output.w) / Double(middle.w) }
        var percent: Int { Int((100 / t).rounded()) }
        var gameScale: String { "\(percent)%" }
        func gameNote(path: String, wukong: Bool) -> String {
            if path == "native" {return deckText("在游戏内选择时域超分，把渲染比例设为 \(gameScale) 左右。", "Choose temporal upscaling in the game and set the render scale to about \(gameScale).")}
            let title = wukong ? deckText("超采样清晰度", "Super Resolution Sampling") : deckText("渲染比例", "Render Scale")
            let source = path == "xess" ? "XeSS" : "DLSS"
            if percent == 100 {
                return deckText("选择 \(source)。等比例模式下部分游戏会停用时域重建。", "Select \(source). Some games disable temporal reconstruction at native resolution.")
            }
            let note = wukong && path == "ngx" ? deckText("清晰度 100 会进入 DLAA。", "A value of 100 enables DLAA. ") : ""
            return deckText("在游戏内选择 \(source)，\(title)设为 \(gameScale) 左右。\(note)实际尺寸由游戏决定。",
                    "Select \(source) in the game and set \(title) to about \(gameScale). \(note)The game determines the actual size.")
        }
        /// Use the observed viewport, not the swapchain. A 16:9 scene on
        /// a taller iPad and ordinary tile rounding must not raise warnings.
        func observedPercent(input:Int, target:Int) -> Int? {
            guard (1...8192).contains(input), (input...8192).contains(target) else { return nil }
            let observed = Double(input) / Double(target)
            let requested = Double(render.w) / Double(middle.w)
            guard abs(observed - requested) > max(0.013, 4 / Double(target)) else { return nil }
            return Int((100 * observed).rounded())
        }
        func shortGuide(wukong:Bool, path:String = "ngx") -> String {
            let value = wukong ? deckText("超采样清晰度", "Super Resolution Sampling") : deckText("渲染比例", "Render Scale")
            let source = path == "xess" ? "XeSS" : "DLSS"
            if percent == 100 { return deckText("游戏内选 \(source)  ·  等比例模式可能只启用空域", "Choose \(source) in the game · Native resolution may use only spatial upscaling") }
            return deckText("游戏内选 \(source)  ·  \(value) \(gameScale)  ·  关闭游戏内帧生成", "In game · \(source) · \(value) \(gameScale) · Turn off frame generation")
        }
        var labels: String { "\(render) → \(middle) → \(output)" }
        var factors: String { deckText("时域 \(BCDLocalFX.factor(t))× · 空域 \(BCDLocalFX.factor(s))×", "Temporal \(BCDLocalFX.factor(t))× · Spatial \(BCDLocalFX.factor(s))×") }
        var encoded: String { "\(render.w),\(render.h),\(middle.w),\(middle.h),\(output.w),\(output.h)" }
    }
    static func clean(_ raw: String) -> String {
        raw.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:" ",with:"")
    }
    static func factor(_ f: Double) -> String { String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),f) }
    static func even(_ n: Double) -> Int { 2 * Int((n/2).rounded()) }
    static func number(_ raw: String) -> Double? {
        let value = clean(raw).replacingOccurrences(of:",",with:".").replacingOccurrences(of:"，",with:".")
        guard value.utf8.count <= 12, value.utf8.allSatisfy({$0 == 46 || (48...57).contains($0)}),
              let n = Double(value), n.isFinite, (1.0...2.0).contains(n) else { return nil }
        return n
    }
    static func fit(_ original: Size?, in screen: Size) -> Size {
        let display = Size(max(screen.w,screen.h) & ~1, min(screen.w,screen.h) & ~1)
        guard let original, original.w >= original.h, abs(original.ratio/display.ratio - 1) > 0.005 else { return display }
        if original.ratio > display.ratio { return Size(display.w,even(Double(display.w)/original.ratio)) }
        return Size(even(Double(display.h)*original.ratio),display.h)
    }
    static func plan(_ values:[String:String], resolution: String, screen: Size) -> Result<Plan?,Issue> {
        let mode = values[key] ?? ""
        guard !mode.isEmpty, mode != "off" else {return .success(nil)}
        guard screen.w > 0, screen.h > 0, max(screen.w,screen.h) <= 8192 else {return .failure(.limits)}
        let output = fit(Size.parse(resolution),in:screen)
        guard output.w >= 640, output.h >= 360 else {return .failure(.limits)}
        if mode == "auto" {
            // Let a newly detected title keep its existing display resolution,
            // including uncommon aspect ratios. Never upscale more than 2x per pass.
            guard let target = Size.parse(resolution), target.w >= 640, target.h >= 360,
                  target.w >= target.h, target.w.isMultiple(of:2), target.h.isMultiple(of:2) else {
                return .failure(.dimensions)
            }
            let fits = (target.w...2*target.w).contains(output.w) && (target.h...2*target.h).contains(output.h)
            return .success(Plan(render:target.scale(1/1.5),middle:target,output:fits ? output : target))
        }
        var render: Size?
        var t: Double?, s: Double?
        if let p = presets.first(where:{$0.0 == mode}) { t = p.2; s = p.3 }
        else if mode == "custom" {
            let text = clean(values[input] ?? "")
            if !text.isEmpty {
                guard let size = Size.parse(text), size.w.isMultiple(of:2), size.h.isMultiple(of:2) else {return .failure(.dimensions)}
                guard abs(size.ratio/output.ratio - 1) <= 0.005 else {return .failure(.ratio)}
                render = size
            }
            for k in [temporal,spatial] {
                let raw = clean(values[k] ?? "")
                guard !raw.isEmpty else {continue}
                guard let n = number(raw) else {return .failure(.scale)}
                if k == temporal {t = n} else {s = n}
            }
        } else {return .failure(.mode)}
        // Even rounding is not reversible. Reuse a valid inferred plan only
        // when the supplied render size matches it in both dimensions.
        let inferred = inferredPlan(output:output,temporal:t ?? 1.5,spatial:s ?? 1.6)
        let plan: Plan?
        if let r = render, r != inferred?.render {
            let middle: Size
            if let temporal = t {
                let q = r.scale(temporal)
                if let spatial = s {
                    let byScreen = output.scale(1/spatial)
                    guard abs(q.w-byScreen.w) <= 2, abs(q.h-byScreen.h) <= 2 else {return .failure(.fit)}
                }
                middle = Size(abs(q.w-output.w)<=1 ? output.w : q.w, abs(q.h-output.h)<=1 ? output.h : q.h)
            } else if let spatial = s {middle = output.scale(1/spatial)}
            else {
                let chosen = max(1,min(1.5,Double(output.w)/Double(r.w)))
                middle = Size(max(output.w/2 + (output.w/2)%2,min(output.w,r.scale(chosen).w)),
                              max(output.h/2 + (output.h/2)%2,min(output.h,r.scale(chosen).h)))
            }
            plan = checkedPlan(render:r,middle:middle,output:output)
        } else {
            plan = inferred
        }
        guard let plan else {return .failure(.limits)}
        return .success(plan)
    }
    private static func inferredPlan(output: Size, temporal: Double, spatial: Double) -> Plan? {
        var w = even(Double(output.w)/spatial), h = even(Double(output.h)/spatial)
        if w*2 < output.w {w += 2}
        if h*2 < output.h {h += 2}
        let middle = Size(w,h)
        let p = middle.scale(1/temporal)
        let first = Size(p.w*2 < w ? p.w+2 : p.w, p.h*2 < h ? p.h+2 : p.h)
        return checkedPlan(render:first,middle:middle,output:output)
    }
    private static func checkedPlan(render first: Size, middle: Size, output: Size) -> Plan? {
        guard first.w >= 256, first.h >= 160, middle.w >= 640, middle.h >= 360,
              first.w <= middle.w, first.h <= middle.h, middle.w <= output.w, middle.h <= output.h,
              middle.w <= first.w*2, middle.h <= first.h*2,
              output.w <= middle.w*2, output.h <= middle.h*2 else {return nil}
        return Plan(render:first,middle:middle,output:output)
    }
}

