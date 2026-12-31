// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct DeckFXPanel: View {
    typealias FX = BCDLocalFX
    let context: DeckFXSession
    @State private var draft: DeckFXDraft
    @State private var issue: String?
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.horizontalSizeClass) private var widthClass
    @ScaledMetric(relativeTo: .subheadline) private var presetWidth: CGFloat = 136
    @FocusState private var field: String?
    private let layer="ideck.fx."

    init(context: DeckFXSession) {
        self.context=context
        var first=context.saved
        #if IDECK_PREVIEW
        if UserDefaults.standard.bool(forKey:"DeckFXCustom") { first.customize() }
        #endif
        _draft=State(initialValue:first)
    }
    private var dirty: Bool { draft.changes != context.saved.changes }
    private var problem: String? { context.problem(draft) }
    private var panelTitle: String {
        if type.isAccessibilitySize { return deckText("分级超分", "Two-Stage") }
        if widthClass == .compact { return deckText("MetalFX 分级超分", "Two-Stage MetalFX") }
        return DeckUpscaling.stagedTitle
    }
    private var plan: FX.Plan? { try? draft.plan(resolution:context.resolution,screen:context.screen).get() }
    private var choices: [(String,String)] {
        var picks=[("",deckText("关闭", "Off"))]
        if context.automaticRoute != nil { picks.append(("auto",deckText("自动", "Automatic"))) }
        return picks+FX.presets.map { ($0.0,$0.1) }+[("custom",deckText("自定义", "Custom"))]
    }
    var body: some View {
        NavigationStack {
            ScrollViewReader { tracker in
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        Text(verbatim:context.title).font(.headline).lineLimit(2).foregroundStyle(DeckInk.muted)
                        VStack(alignment: .leading, spacing: 8) {
                            presets
                            Text(deckText("档位下方依次是时域倍率和空域倍率。第二项为 1 时只做时域重建。",
                                          "Presets show the temporal scale first, then the spatial scale. A second value of 1 means temporal only."))
                                .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        if draft.enabled {
                            if draft.automatic {
                                Label(automaticNote,systemImage:"sparkles")
                                    .font(.subheadline).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
                            } else { sourcePicker }
                            if draft.custom { manual }
                            if let issue=problem {
                                Label(issue,systemImage:"exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.medium)).foregroundStyle(DeckInk.warning)
                                    .fixedSize(horizontal:false,vertical:true)
                            } else if let plan {
                                geometry(plan)
                                instructions(plan)
                            }
                        } else {
                            Label(deckText("关闭分级超分后，恢复原分辨率并沿用「游戏选项 › 推荐 › 超分」里的纯空域设置。",
                                           "Turning this off restores the original resolution and your spatial setting. Find Upscaling on the first tab of Game Options."),systemImage:"display")
                                .font(.subheadline).foregroundStyle(DeckInk.muted)
                        }
                        if let last=context.last { receipt(last) }
                        if let issue { Text(verbatim:issue).foregroundStyle(DeckInk.danger).font(.callout) }
                        if dirty {
                            Text(deckText("仅保存到这个游戏，下次启动生效。", "Applies only to this game, starting next launch."))
                                .font(.footnote).foregroundStyle(DeckInk.muted)
                        }
                    }
                    .padding(.horizontal,21).padding(.top,12).padding(.bottom,30)
                    .frame(maxWidth:740,alignment:.leading).frame(maxWidth:.infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of:focus.focused) { _,id in
                    guard focus.controllerActive, let id, id.hasPrefix(layer) else {return}
                    withAnimation(reduce ? nil : DeckInk.quick) { tracker.scrollTo(id) }
                }
            }
            .background(DeckInk.backdrop.ignoresSafeArea())
            .navigationTitle(panelTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(dirty ? deckText("取消", "Cancel") : deckText("完成", "Done")) { dismiss() }
                        .accessibilityIdentifier("fx.close")
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button(deckText("保存", "Save"),action:save).disabled(!dirty || problem != nil)
                        .opacity(dirty && problem == nil ? 1 : 0.46)
                        .accessibilityIdentifier("fx.save")
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button(deckText("完成", "Done")) { field=nil }
                }
            }
        }
        .interactiveDismissDisabled(dirty)
        .deckDarkPresentation()
        .foregroundStyle(.white)
        .tint(DeckInk.active)
        .onChange(of:draft) { _,_ in issue=nil; controls() }
        .onAppear {
            focus.openLayer(layer)
            focus.focused=optionID(draft.mode)
            controls()
        }
        .onDisappear {
            if focus.ownsLayer(layer) { focus.closeLayer(layer) }
        }
    }
    private func optionID(_ key: String) -> String { layer+"preset."+(key.isEmpty ? "off" : key) }
    private func controls() {
        guard focus.ownsLayer(layer) else { return }
        var bindings:[(BCDHint,() -> Void)]=[
            (.init(button:.a,title:deckText("选择", "Select")),{}),
            (.init(button:.b,title:deckText("返回", "Back")),{ if field != nil { field=nil } else { dismiss() } })
        ]
        if dirty && problem == nil { bindings.append((.init(button:.x,title:deckText("保存", "Save")),save)) }
        focus.setHandlers(bindings)
    }
    private func save() {
        guard dirty, problem == nil else { return }
        do {
            try context.commit(draft)
            dismiss()
        } catch let error as DeckFXWriteError { issue=error.message }
        catch { issue=DeckFXWriteError.unavailable.message }
    }
    private func choose(_ value: String) {
        field=nil
        withAnimation(reduce ? nil : DeckInk.quick) {
            draft.mode=value
            if draft.automatic, let source=context.automaticRoute?.source { draft.source=source }
        }
    }
    private var presets: some View {
        // Allow for “Temporal Only” and the other longer English labels.
        // Keep the short Chinese presets together on compact phones.
        let width = min(250, DeckLanguage.isChinese ? presetWidth / 2 : presetWidth)
        return LazyVGrid(columns:[GridItem(.adaptive(minimum:width),spacing:8)],spacing:8) {
            ForEach(choices,id:\.0) { choice in
                let selected=draft.mode == choice.0
                let id=optionID(choice.0)
                Button { choose(choice.0) } label: {
                    VStack(spacing:6) {
                        Text(verbatim:choice.1).font(.subheadline.bold())
                            .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                        if let p=FX.presets.first(where: { $0.0==choice.0 }) {
                            Text(verbatim:factor(p.2)+" × "+factor(p.3))
                                .font(.caption2.monospacedDigit()).opacity(0.8)
                        } else {
                            Image(systemName:choice.0.isEmpty ? "power" : choice.0 == "auto" ? "sparkles" : "slider.horizontal.3").font(.caption)
                        }
                    }
                    .padding(8).frame(maxWidth:.infinity,minHeight:60)
                    .foregroundStyle(selected ? DeckInk.onAccent : DeckInk.shell)
                    .background(selected ? DeckInk.active : DeckInk.inset,in:RoundedRectangle(cornerRadius:11))
                }
                .buttonStyle(DeckPress()).bcdFocusable(id,cornerRadius:11) { choose(choice.0) }.id(id)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(id)
            }
        }
    }
    private func factor(_ number: Double) -> String {
        String(format:"%g",locale:Locale(identifier:"en_US_POSIX"),number)
    }
    private var automaticNote: String {
        if context.automaticRoute?.dual == true {
            return deckText("优先使用 DLSS。游戏调用 XeSS 时自动接入 MetalFX，无需切换 GLaDiOS 设置。",
                    "Choose DLSS first. If the game uses XeSS, GLaDiOS automatically routes it to MetalFX. No settings change is needed.")
        }
        if context.automaticRoute == .standby {
            return deckText("已为动态加载准备 XeSS 接口。尚未检测到超分组件，游戏需要支持并调用 XeSS。",
                    "The XeSS interface is ready for dynamic loading. No upscaler was detected. The game must support and call XeSS.")
        }
        return draft.xess ? deckText("检测到 XeSS 超分组件。游戏调用 XeSS 时由 MetalFX 执行时域重建。",
                "XeSS upscaling detected. MetalFX performs temporal reconstruction when the game calls XeSS.")
                          : deckText("检测到 DLSS 超分组件。本次启动会向游戏提供 NVIDIA 显卡信息和 MetalFX 接口。",
                                  "DLSS upscaling detected. GLaDiOS will report an NVIDIA GPU and provide the MetalFX interface for this session.")
    }
    private var sourcePicker: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(deckText("第一段时域重建", "First Stage · Temporal Reconstruction")).font(.subheadline.bold())
            LazyVGrid(columns:[GridItem(.adaptive(minimum:type.isAccessibilitySize ? 230 : 155),spacing:7)],spacing:7) {
                route("ngx","DLSS → MetalFX","cpu")
                if context.canXeSS || draft.xess { route("xess","XeSS → MetalFX","cpu") }
                route("native",deckText("游戏自身", "In-game"),"gamecontroller")
            }
            if draft.ngx {
                Text(deckText("仅本次游戏会话向游戏报告 NVIDIA 显卡。需要 64 位 DX12 游戏提供 DLSS 超分辨率。",
                        "GLaDiOS reports an NVIDIA GPU only for this session. Requires a 64-bit DX12 game with DLSS Super Resolution."))
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            } else if draft.xess {
                Text(deckText("需要 64 位 DX12 游戏提供 XeSS 超分辨率。游戏调用 XeSS 接口时由 MetalFX 执行时域重建，不运行 Intel XeSS 算法。",
                        "Requires a 64-bit DX12 game with XeSS Super Resolution. MetalFX handles temporal reconstruction through the XeSS interface. Intel’s algorithm won’t run."))
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            } else {
                Text(deckText("保留游戏自己的时域算法。在游戏中调整渲染比例，GLaDiOS 负责最后的空域放大。",
                        "Keep the game’s temporal upscaler. Adjust the render scale in the game. GLaDiOS handles the final spatial upscale."))
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    private func route(_ key:String,_ title:String,_ icon:String) -> some View {
        let current=draft.source == key
        let id=layer+"backend."+key
        let pick={ draft.source=key }
        return Button(action:pick) {
            HStack(spacing:7) {
                Image(systemName:current ? "checkmark.circle.fill" : icon)
                Text(verbatim:title).font(.subheadline.bold()).minimumScaleFactor(0.8)
            }
            .padding(.horizontal,7).frame(maxWidth:.infinity,minHeight:45)
            .background(current ? DeckInk.active.opacity(0.16) : DeckInk.inset,in:RoundedRectangle(cornerRadius:11))
            .foregroundStyle(current ? DeckInk.active : DeckInk.shell)
        }.buttonStyle(DeckPress()).bcdFocusable(id,cornerRadius:11,action:pick).id(id)
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier(id)
    }

    private var manual: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(deckText("自定义", "Custom")).font(.headline)
                Spacer()
                Button(deckText("全部自动", "Set All to Auto")) { draft.input=""; draft.temporal=""; draft.spatial="" }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(DeckInk.active)
                    .frame(minHeight:44)
            }
            manualField(deckText("渲染分辨率", "Render Resolution"),deckText("宽 × 高", "Width × Height"),FX.input,$draft.input)
            Divider()
            manualField(deckText("时域倍率", "Temporal Scale"),"1.00 – 2.00",FX.temporal,$draft.temporal)
            Divider()
            manualField(deckText("空域倍率", "Spatial Scale"),"1.00 – 2.00",FX.spatial,$draft.spatial)
            Text(deckText("留空自动推算。可填任意两项，三项都填时需与最终分辨率吻合。分辨率使用偶数宽高。",
                    "Leave fields blank to calculate them automatically. Enter any two values. If you enter all three, they must match the output resolution. Width and height must be even."))
                .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
        }
        .padding(15).background(DeckInk.inset,in:RoundedRectangle(cornerRadius:15))
    }
    private func manualField(_ title:String,_ hint:String,_ key:String,_ binding:Binding<String>) -> some View {
        let id=layer+key
        let stacked = type.isAccessibilitySize || !DeckLanguage.isChinese
        let layout = stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:6))
                             : AnyLayout(HStackLayout(spacing:8))
        return layout {
            Text(verbatim:title).font(.subheadline.weight(.medium))
            if !stacked { Spacer(minLength:4) }
            TextField(deckTitle: hint, text: binding)
                .font(.body.monospacedDigit()).multilineTextAlignment(.trailing)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .keyboardType(key==FX.input ? .asciiCapable : .decimalPad)
                .submitLabel(.done).onSubmit { field=nil }
                .padding(.horizontal,12).frame(maxWidth:stacked ? .infinity : 185,minHeight:44)
                .background(DeckInk.base,in:RoundedRectangle(cornerRadius:8))
                .focused($field,equals:key)
                .onChange(of:binding.wrappedValue) { _, value in
                    if value.count>24 { binding.wrappedValue=String(value.prefix(24)) }
                }
                .accessibilityLabel(Text(verbatim:title))
                .accessibilityIdentifier(id)
        }.bcdFocusable(id,cornerRadius:9) { field=key }.id(id)
    }
    private func geometry(_ plan: FX.Plan) -> some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:6) {
                Text(deckText("预计输出", "Estimated Output")).font(.headline)
                Spacer()
                if !draft.custom {
                    Button(deckText("基于此档微调", "Fine-Tune This Preset")) {
                        withAnimation(reduce ? nil : DeckInk.quick) { draft.customize() }
                    }.font(.subheadline.weight(.semibold)).foregroundStyle(DeckInk.active)
                        .frame(minHeight:44)
                        .bcdFocusable(layer+"customize") { draft.customize() }.id(layer+"customize")
                }
            }
            ViewThatFits(in:.horizontal) {
                HStack(spacing:9) {
                    phase(deckText("渲染", "Render"),plan.render,DeckInk.muted)
                    arrow
                    phase(draft.bridged ? deckText("时域重建", "Temporal Reconstruction") : deckText("游戏输出", "Game Output"),plan.middle,DeckInk.active)
                    arrow
                    phase(plan.middle==plan.output ? deckText("直接输出", "Direct Output") : deckText("空域放大", "Spatial Upscaling"),plan.output,DeckInk.success)
                }
                VStack(alignment:.leading,spacing:10) {
                    compactPhase(deckText("渲染", "Render"),plan.render,DeckInk.muted)
                    compactPhase(draft.bridged ? deckText("时域重建", "Temporal Reconstruction") : deckText("游戏输出", "Game Output"),plan.middle,DeckInk.active)
                    compactPhase(plan.middle==plan.output ? deckText("直接输出", "Direct Output") : deckText("空域放大", "Spatial Upscaling"),plan.output,DeckInk.success)
                }
            }
            Text(verbatim:plan.factors).foregroundStyle(DeckInk.muted).font(.subheadline.monospacedDigit())
        }.padding(16).background(DeckInk.inset,in:RoundedRectangle(cornerRadius:15))
    }
    private var arrow: some View {
        Image(systemName:"arrow.right").font(.caption.bold()).foregroundStyle(DeckInk.dim)
    }
    private func phase(_ title:String,_ size:FX.Size,_ color:Color) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text(verbatim:title).font(.caption.weight(.medium)).foregroundStyle(color)
            Text(verbatim:size.description).font(.headline.monospacedDigit()).fixedSize()
                .contentTransition(.numericText())
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func compactPhase(_ title:String,_ size:FX.Size,_ color:Color) -> some View {
        HStack {
            Text(verbatim:title).font(.subheadline.weight(.medium)).foregroundStyle(color)
            Spacer()
            Text(verbatim:size.description).font(.headline.monospacedDigit())
        }
    }
    private func instructions(_ plan: FX.Plan) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Label(deckText("游戏内设置", "In-Game Settings"),systemImage:"gamecontroller.fill").font(.subheadline.bold())
            let dual = draft.automatic && context.automaticRoute?.dual == true
            Text(verbatim:dual ? deckText("优先选 DLSS。若游戏只提供 XeSS，请选 XeSS 并应用。", "Choose DLSS first. If the game only offers XeSS, select it and apply.")
                               : plan.gameNote(path:draft.source,wukong:context.wukong))
                .font(.callout).fixedSize(horizontal:false,vertical:true)
            if draft.bridged {
                Text(deckText("请关闭游戏内的帧生成。如需插帧，可在「游戏选项 › 推荐 › 帧生成」中选择 MetalFX。",
                        "Turn off frame generation in the game. To use MetalFX frame generation, open Game Options and select Frame Generation on the first tab."))
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            }
            if plan.middle != plan.output {
                Text(deckText("界面和字幕随最后一段放大。如文字偏糊，可降低空域倍率。",
                        "The final stage also scales the interface and subtitles. Lower the spatial scale if text looks blurry."))
                    .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            }
            if context.overrides {
                Label(deckText("现有启动参数指定了分辨率，游戏可能沿用该值。", "Launch arguments specify a resolution that the game may use instead."),systemImage:"exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(DeckInk.warning)
            }
        }
    }
    private func receipt(_ last: DeckFXHistory) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Label(deckText("上次运行实测", "Last Session"),systemImage:"waveform.path.ecg").font(.headline)
            Text(verbatim:last.status).font(.subheadline.weight(.medium))
                .foregroundStyle(last.temporal == nil ? .white : DeckInk.success)
            if draft.bridged, draft.enabled, !dirty, let plan, let widths=last.temporalWidths,
               let actual=plan.observedPercent(input:widths.input,target:widths.target) {
                Label(deckText("上次记录的时域输入约为 \(actual)%，当前目标为 \(plan.gameScale)。请核对游戏内的清晰度或动态分辨率。",
                        "The last temporal input was about \(actual)%. The current target is \(plan.gameScale). Check in-game sharpness or dynamic resolution."),systemImage:"exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(DeckInk.warning).fixedSize(horizontal:false,vertical:true)
            }
            if let item=last.temporal { measurement(deckText("时域", "Temporal"),item) }
            if let item=last.spatial { measurement(deckText("空域", "Spatial"),item) }
            Text(verbatim:last.detail).foregroundStyle(DeckInk.muted).font(.footnote)
                .fixedSize(horizontal:false,vertical:true)
        }
        .frame(maxWidth:.infinity,alignment:.leading).padding(16)
        .background(DeckInk.inset,in:RoundedRectangle(cornerRadius:15))
    }
    private func measurement(_ label:String,_ item:String) -> some View {
        HStack(spacing:8) {
            Text(verbatim:label).foregroundStyle(DeckInk.muted)
            Spacer()
            Text(verbatim:item).font(.subheadline.monospacedDigit()).minimumScaleFactor(0.82)
        }.font(.subheadline)
    }
}
