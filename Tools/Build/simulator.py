"""Compile the same GLaDiOS views against local, offline BCD simulator adapters."""
import argparse, json, os, plistlib, runpy, shutil, subprocess, sys, tempfile
import app_version
import brand_copy
from pathlib import Path
from options import compile_options, fex_profiles

source = Path(__file__).resolve().parents[2]
root = source.parent
p = argparse.ArgumentParser()
p.add_argument('--engine', type=Path, default=root/'work/bcd/r18/native')
p.add_argument('--out', type=Path, default=root/'work/bcd/r18/private/sim')
p.add_argument('--incremental', action='store_true',help='For local iterations only. Use a full build after changing shared SwiftUI modifiers.')
p.add_argument('--fex-profile', choices=['template', *fex_profiles()[1]], default='template',
               help='Preview the selected settings only. The simulator UI host does not load Wine.')
p.add_argument('--mac-session', action='store_true', help='Include the offline integrated Mac session sample.')
opt = p.parse_args()
engine, out = opt.engine.resolve(), opt.out.resolve()
app = engine/'app/Madeira'
sample = engine/'app/BCDPreview'
preview = runpy.run_path(str(engine/'tools/ui-preview.py'))
out.mkdir(exist_ok=True, parents=True)
obj = out/'obj'
obj.mkdir(exist_ok=True)
dist = out/'GLaDiOSPreview.app'
dist.mkdir(exist_ok=True)
binary = dist/'GLaDiOSPreview'
name = 'local.ideck.preview'
def write(p, data):
    if not p.exists() or p.read_bytes() != data: p.write_bytes(data)
def invoke(*cmd):
    subprocess.run([str(s) for s in cmd],check=True)

sources = sorted(f for f in app.glob("BCD*.swift") if f.name not in preview["ENGINE_BOUND"])
sources += sorted(sample.glob("*.swift"))
sources.append(app / "TouchGamepad.swift")
# Use the actual 1023 engine catalog. The upstream preview models older
# options, including one no longer shipped. Keep its in-memory backend.
sources += [app/'ConfigCatalog.swift',app/'ConfigCatalog.generated.swift',app/'GuestDisplay.swift']
previewSettings=sample/'BCDSettingsPreviewData.swift'
for source_name,old,new in (
    ('BCDPreviewData', '    func play(_ game: BCDGame) {',
     '    func play(_ game: BCDGame) {\n        DeckCloudPreview.shared.game = game'),
    ('BCDPreviewData', '    func uninstall(_ game: BCDGame) {}',
     '    func uninstall(_ game: BCDGame) { DeckFocusWalk.gameWrites.append("uninstall=" + game.id) }'),
    ('BCDPreviewData', '"From DESKTOP-PC on this network · 790 MB so far"',
     'deckText("来自局域网内的 DESKTOP-PC · 已传输 790 MB", "From DESKTOP-PC on this network · 790 MB so far")'),
    ('BCDPreviewSession', '''"Steam couldn't start the game (error 8). Look in the diagnostic log for why."''',
     '''deckText("Steam 未能启动游戏（错误 8）。请查看诊断日志了解原因。", "Steam couldn't start the game (error 8). Look in the diagnostic log for why.")'''),
    ('BCDPreviewSession', '"Installing the Visual C++ runtime (2 of 3)…"',
     'deckText("正在安装 Visual C++ 运行库（第 2 项，共 3 项）…", "Installing the Visual C++ runtime (2 of 3)…")'),
    ('BCDPreviewSession', '"These run once for this game. The next start skips them."',
     'deckText("此游戏只需安装一次，下次启动时会跳过。", "These run once for this game. The next start skips them.")'),
    ('BCDPreviewSession', '        return store.games.first { $0.id == "367520" }',
     '''        if spec.hasPrefix("starting"), UserDefaults.standard.string(forKey: "DeckFactSample") == "cloud-synced",
           let synced = store.games.first(where: { $0.id == "steam.2358720" }) { return synced }
        if let demo = store.games.first(where: { $0.id == "steam.9100001" }) { return demo }
        return store.games.first { $0.id == "367520" }'''),
    # In a portrait phone preview there may be no rotation after launch.
    # Mount the session layer with the requested menu already populated.
    ('BCDPreviewSession', 'd.build = "602"', 'd.build = DeckRelease.current.tag'),
    ('BCDPreviewSession','    @StateObject private var hud = BCDSessionHUDModel()',
     '''    @StateObject private var hud = BCDSessionHUDModel()
    @State private var stageReady = false'''),
    ('BCDPreviewSession','                BCDSessionLayer(hud: hud, actions: actions)',
     '                if stageReady { BCDSessionLayer(hud: hud, actions: actions) }'),
    ('BCDPreviewSession','.onAppear(perform: setUp)', '''.onAppear {
            setUp()
            stageReady = true
        }'''),
    ('BCDTouchPreview','BCDTouchPlayBar(visible: true, showsLayouts: true,',
     'DeckPlayBar(viewport: screen, insets: insets, visible: true, showsLayouts: true, report: { _ in },'),
    ('BCDTouchPreview','screen: CGSize, held names:', 'screen: CGSize, insets: EdgeInsets = .init(), held names:'),
    ('BCDTouchPreview','Self.controllerLayout(screen)', 'Self.controllerLayout(screen, insets: insets)'),
    ('BCDTouchPreview','spec == "touch-picker", screen: screen,',
     'spec == "touch-picker", screen: screen, insets: insets,'),
    ('BCDTouchPreview','.onChange(of: screen) { _, _ in configure() }',
     '''.onChange(of: screen) { _, _ in configure() }
        .onChange(of: insets) { _, _ in configure() }'''),
    ('BCDTouchPreview','func done() { select(nil) }',
     '@Published var deckEditing = false\n    func done() { select(nil); deckEditing = false }'),
    # The in-memory preview actions always complete. Match the layout picker's success contract.
    ('BCDTouchPreview','func chooseLayout(_ id: String, keepCurrentFirst: Bool) { layouts.activeID = id; layouts.unsaved = false }',
     '''@discardableResult func chooseLayout(_ id: String, keepCurrentFirst: Bool) -> Bool {
        layouts.activeID = id
        layouts.unsaved = false
        return true
    }'''),
    ('BCDTouchPreview','func newLayout(keepCurrentFirst: Bool) { saveAsNewLayout(); items = []; baseline = [] }',
     '''@discardableResult func newLayout(keepCurrentFirst: Bool) -> Bool {
        saveAsNewLayout()
        items = []
        baseline = []
        return true
    }'''),
    ('BCDPreviewSession','BCDTouchMenuSection(state: touch.menuState, actions: touch, opened: {})',
     '''BCDTouchMenuSection(state: touch.menuState, actions: touch, opened: {})
            .onAppear {
                touch.configure(keys: false, screen: UIScreen.main.bounds.size)
                touch.layouts.unsaved = UserDefaults.standard.bool(forKey: "DeckUnsaved")
            }'''),
    ('BCDPreviewSession','final class BCDPreviewMenuSource: BCDSessionMenuSource {',
     '''final class BCDPreviewMenuSource: BCDSessionMenuSource, DeckSessionToolbar {
    var deckBarHidden: Bool { !desk && !bar.visible }
    private var menuChord = BCDMenuChord.backStart'''),
    ('BCDPreviewSession','    private var eco = false, padMode = "keys", padAPI = "xinput"',
     '    private var bar = DeckPlayVisibility()\n    private var eco = false, padMode = "keys", padAPI = "xinput"'),
    ('BCDPreviewSession','                out.append(BCDMenuSection(id: "controller", title: "Controller", rows: [',
     """                out.append(BCDMenuSection(id: "deckBar", rows: [
                    BCDMenuRow(id: "deckBar", title: deckText("显示游戏悬浮栏", "Show Floating Bar"), detail: DeckPlayVisibility.hint,
                               kind: .toggle(bar.visible))
                ]))
                out.append(BCDMenuSection(id: "mm.menu", rows: [
                    BCDMenuRow(id: "mm.chord", title: deckText("用手柄打开此菜单", "Open this menu from a controller with"),
                               kind: .choice(BCDMenuChord.choices.map { BCDChoice(id: $0.id, title: $0.title) }, selected: menuChord.rawValue)),
                    BCDMenuRow(id: "mm.gest", title: deckText("手势", "Gestures"), symbol: "hand.tap",
                               kind: .page("mm.gestures", value: nil))
                ]))
                out.append(BCDMenuSection(id: "controller", title: "Controller", rows: ["""),
    ('BCDPreviewSession','        if let inputPage = BCDInputMenu.page(id,',
     r'''        if id == "mm.gestures" {
            let sections = BCDGestureHelp.sections(pointer: pointer, desktop: desk, touchControls: true, chord: menuChord)
            return BCDMenuPage(id: id, title: deckText("手势", "Gestures"), sections: sections.enumerated().map { i, section in
                BCDMenuSection(id: "mm.gest.\(i)", title: section.title, rows: section.lines.enumerated().map { j, text in
                    BCDMenuRow(id: "mm.gest.\(i).\(j)", title: text, kind: .note(.soft))
                })
            })
        }
        if let inputPage = BCDInputMenu.page(id,'''),
    ('BCDPreviewSession','        case "eco": eco = on',
     '        case "deckBar": bar.setVisible(on)\n        case "eco": eco = on'),
    ('BCDPreviewSession','    private var fps = "1", scale = "fit", overlay = true',
     '''    private var frames = DeckFrameMode.off
    private var fps = "1", scale = "fit", overlay = true'''),
    # The selected button follows the live value. The sample's fixed 60 FPS
    # caption becomes stale as soon as a player changes the limit.
    ('BCDPreviewSession','title: "Frame-rate limit", detail: "60 frames a second.",', 'title: "Frame-rate limit",'),
    ('BCDPreviewSession','symbol: "icloud.and.arrow.up", kind: .action())]',
     'symbol: "icloud.and.arrow.up", kind: .action(), confirm: .deckUploadAndClose)]'),
    ('BCDPreviewSession','            out.append(BCDMenuSection(id: "scale", title: "Picture", rows: [',
     '''            if !desk, let section = DeckFramePicker.preview.section(saved: frames, running: .off, session: .locked) {
                out.append(section)
            }
            out.append(BCDMenuSection(id: "scale", title: "Picture", rows: ['''),
    ('BCDPreviewSession','        case "fps": fps = value',
     '''        case "mm.chord": menuChord = BCDMenuChord(rawValue: value) ?? .backStart
        case "mm.frames": frames = DeckFrameMode(rawValue: value) ?? .off
        case "fps": fps = value'''),
    ('BCDTouchPreview','name: "Full controller"', 'name: deckText("完整手柄", "Full Controller")'),
    ('BCDTouchPreview','name: "Custom Layout 1"', 'name: deckText("自定义布局 1", "Custom Layout 1")'),
    ('BCDTouchPreview','name: "Racing"', 'name: deckText("赛车手柄", "Racing")'),
    ('BCDTouchPreview','nextName: "Custom Layout 2"', 'nextName: deckText("自定义布局 2", "Custom Layout 2")'),
    ('BCDPreviewSession','Drag to move the pointer, as on a trackpad. A tap clicks.',
     'Drag to move the pointer, as on a trackpad. A tap clicks. A game that looks around or aims with the mouse needs Mouse-look.'),
    ('BCDPreviewSession','detail: "Type into the game; Esc, Ctrl, Alt and the arrows are above the keys.", symbol: "keyboard", kind: .action()),',
     '''symbol: "keyboard", kind: .action()),
                        BCDMenuRow(id: "keybar", title: deckText("按键栏", "Key bar"), symbol: "keyboard.badge.ellipsis", kind: .action()),'''),
    # The preview does not load BCDHUDLive. Supply its two types of obstacles
    # from the real overlay geometry in the preview driver.
    ('BCDSession','DeckPlayLive(viewport: geo.size, insets: insets, report:',
     'DeckPlayLive(viewport: geo.size, insets: insets, performance: hud.performance, report:'),
    ('BCDPreviewSession','            source.menu = menu\n            menu.custom["touch"]',
     '''            source.menu = menu
            source.onClose = { [weak hud] in hud?.menu = nil }
            menu.openedWithPad = UserDefaults.standard.bool(forKey: "DeckSessionPad")
            menu.custom["touch"]'''),
    ('BCDGamePageSample', "Fit shows the whole picture, with bars where its shape differs from the screen's. Fill covers the screen and crops.",
     "适应会保留完整画面。比例不同时会有黑边。填充会裁切画面，拉伸会改变画面比例。"),
    ('BCDGamePageSample', "Direct3D 11 and 12 games draw at the resolution above, and Apple's MetalFX enlarges the picture by this much.",
     "Direct3D 11 和 12 游戏按上方分辨率绘制，再由 MetalFX 放大。"),
    ('BCDGamePageSample','guard game.state.isInstalled else { return d }',
     'guard game.state.isInstalled else { DeckFixtures.facts(&d, game:game); return d }'),
    ('BCDGamePageSample','    func set(_ setting: String, to value: String, for game: BCDGame) {',
     '''    func set(_ setting: String, to value: String, for game: BCDGame) {
        if ["fps", "touch", "metalfx-upscale", "deckMacSpatial", "deckMacPadKeys"].contains(setting) || BCDLocalFX.settings.contains(setting) {
            DeckFocusWalk.gameWrites.append(setting + "=" + value)
        }'''),
    ('BCDGamePageSample','        return d\n    }\n\n    func opened',
     '        DeckFixtures.facts(&d, game:game, values:values[game.id] ?? [:])\n        return d\n    }\n\n    func opened'),
    ('BCDControllerHubSample','reading.noteLast("Cross", .a)','reading.noteLast(BCDPadControl.a.title(.playStation), .a)'),
    ('BCDPreviewDock','s.lastResult = "BCD Dock ended without errors."','s.lastResult = deckText("GLaDiOS Dock 已正常退出。", "GLaDiOS Dock ended without errors.")'),
    ('BCDPreviewJIT','            s.message = "The built-in helper has attached."', '''            s.message = deckText("内置辅助进程已附加。", "The built-in helper has attached.")
            if UserDefaults.standard.bool(forKey:"DeckJITOff") {
                s.now = .off
                s.message = nil
                s.probe = .notRun
                s.shortcutOn = false
                s.localRouteDetected=DeckJITNetwork.shared.connected
                s.embeddedVPN=true
                if UserDefaults.standard.bool(forKey:"DeckUnpaired") { s.pairingFile = .none }
            }'''),
    ('BCDFocus','    private var frames: [String: CGRect] = [:]','''    private var frames: [String: CGRect] = [:]
    var testFrames:[String:CGRect] { frames.filter { reachable($0.key) } }
    var testActions:[String] { actions.keys.filter { reachable($0) }.sorted() }'''),
):
    i=next(i for i,f in enumerate(sources) if f.stem==source_name)
    original=sources[i].read_text()
    if source_name == 'BCDGamePageSample' and old.startswith(('Fit shows', 'Direct3D 11 and 12')):
        old, new = json.dumps(old), 'deckText(' + json.dumps(new,ensure_ascii=False) + ', ' + json.dumps(old) + ')'
    assert original.count(old)==1, (source_name,old[:50])
    sources[i]=obj/(source_name+'.swift')
    write(sources[i],original.replace(old,new).encode())
# There is no TouchControl storage model in the offline adapter. Map the
# production preset directly to the controls drawn by the shared touch layer.
touch = next(f for f in sources if f.stem == 'BCDTouchPreview')
data = touch.read_text()
a = data.index('    static func controllerLayout(_ screen: CGSize)')
b = data.index('    /// Controls with looks of their own', a)
write(touch, (data[:a] + '''    static func controllerLayout(_ screen: CGSize, insets: EdgeInsets) -> [BCDTouchItem] {
        let layout = DeckPadLayout(width: screen.width, height: screen.height,
                                   left: insets.leading, right: insets.trailing,
                                   top: insets.top, bottom: insets.bottom)
        return layout.buttons().map {
            BCDTouchItem(id: UUID(), x: $0.x, y: $0.y, scale: $0.diameter / BCDTouchGeometry.base,
                         action: .pad($0.name))
        }
    }

''' + data[b:]).encode())
# Reuse the exact bilingual JIT wait and recovery messages in the offline
# session. The live helper itself is not linked into the preview.
session = next(f for f in sources if f.stem == 'BCDPreviewSession')
text = session.read_text()
live = (app/'StikJITHelper.swift').read_text()
start = live.index('    static var waitWords:')
words = live[start:live.index('\n\n', live.index('    static var stalledWords:', start))]
words = words.replace('var waitWords:', 'var poolWaitWords:').replace('var stalledWords:', 'var poolStalledWords:')
end = text.index('\n    ///', text.index('    static let poolStalledWords ='))
write(session, (text[:text.index('    static let poolWaitWords =')] + words + text[end:]).encode())
# Exercise the same display picker as on device, including its physical panel.
i = next(i for i,f in enumerate(sources) if f.stem == 'BCDGamePageSample')
data = sources[i].read_text()
# The Epic cloud sample also shows the same sign-in note as the live game page.
epic_note = 'd.storeNote = game.store == .epic ? '
assert data.count(epic_note) == 1
epic_english = data.split(epic_note, 1)[1].splitlines()[0]
epic_chinese = json.loads((source/'Tools/Localization/Settings.json').read_text())['BCDEpic/BCDEpicRules'][epic_english]
data = data.replace(epic_note + epic_english, epic_note + f'deckText({epic_chinese}, {epic_english})')
a = data.index('        var resolution = BCDGameSetting(id: "resolution"')
b = data.index('        let fps = choice(', a)
data = data[:a]+'''        let resolution = DeckResolutionPicker.setting(
            value(game, "resolution", DeckDisplayPolicy.followPanel), metalFX: false)
        let size = resolution.value == DeckDisplayPolicy.followPanel ? ResolutionChoices.defaultValue : resolution.value
'''+data[b:]
data = data.replace('headline: resolution.value.replacingOccurrences', 'headline: size.replacingOccurrences')
# The sample is a game, not the Windows desktop.
a = data.index('                choice("orientation",')
b = data.index('                fps,', a)
data = data[:a]+data[b:]
a = data.index('                toggle("framegen",')
b = data.index('            ], headline: size.', a)
data = data[:a]+data[b:]
data = data.replace('                fps,', '''                fps,
                DeckFramePicker.preview.setting(DeckFrameMode(rawValue: value(game, "framegen", "")) ?? .off),''')
data = data.replace('case "resolution", "fps",', 'case "resolution", "fps", "framegen",')
a = data.index('    static let resolutions: [BCDGameChoice] = {')
b = data.index('    }()', a) + len('    }()')
write(sources[i], (data[:a]+data[b:]).encode())
if previewSettings in sources:
    i=sources.index(previewSettings)
    data=previewSettings.read_text()
    # Match the local-only controls backend in the installed app.
    share_start = data.index('    var canShareLayouts:')
    controls_start = data.index('    @Published private(set) var touchControls', share_start)
    data = data[:share_start] + data[controls_start:]
    memory = 'let status = BCDMemoryStatus(limitBytes: 6_379_000_000, deviceBytes: 8_589_934_592, increasedLimit: true,'
    assert data.count(memory) == 1
    data = data.replace(memory, '''let status = BCDMemoryStatus(
        limitBytes: DeckMemoryAccess.current().limitMiB.map { Int64($0) << 20 }, deviceBytes: 8_589_934_592,
        increasedLimit: DeckMemoryAccess.current().granted,''')
    # Capture actual writes to the simulated backend, independently of the
    # highlighted row. No code in this block is part of the device build.
    handler='func setBackgroundCPU(_ percent: String) { backgroundCPU = percent }'
    assert data.count(handler)==1
    data=data.replace(handler,'func setBackgroundCPU(_ percent: String) { DeckFocusWalk.cpuWrites.append(percent); backgroundCPU = percent }')
    readout='["Last: Cross (A)", "Left stick   x +0.00  y +0.00", "Right stick  x +0.31  y -0.12", "Triggers     L 0.00  R 0.84"]'
    assert data.count(readout)==1
    data=data.replace(readout,'BCDPadReading(rightX: 0.31, rightY: -0.12, rightTrigger: 0.84, last: BCDPadControl.a.title(.playStation)).deckTestLines')
    data = app_version.preview(data)
    # These are sample records only. Never rewrite users’ feedback or legal notices.
    for en,zh in {
        'Xbox controller':'完整手柄',
        "The helper's memory stayed outside BCD's limit (sample).":'助手内存未计入 GLaDiOS 的内存上限（示例）。',
        'Custom Layout 1':'自定义布局 1',
        'Custom Layout 2':'自定义布局 2',
        'Sample Wine 12 registry copy in Files › BCD › Wine 12 Copies.':'示例注册表副本位于「文件 › GLaDiOS › Wine 12 Copies」。',
        'Copy made: 312 files, 14.2 MB, in Files › BCD › Prefix Copies › 2026-10-25 14.32.07.':'副本已保存，312 个文件，14.2 MB，位于「文件 › GLaDiOS › Prefix Copies › 2026-10-25 14.32.07」。',
        'A button to hide the touch controls for a while':'希望增加临时隐藏触控按键的按钮',
        'Hollow Knight shows a black screen after the logo':'空洞骑士在显示标志后出现黑屏',
        'Text("BCD").font(.body.weight(.semibold))':'Text(verbatim:"上游项目").font(.body.weight(.semibold))',
        'A fork of Madeira by Will Faust and its contributors, below.':'基于 Will Faust 和其他贡献者开发的 Madeira，详见下方。'
    }.items():
        assert data.count(en)==1,en
        if en.startswith('Text('):
            data = data.replace(en, 'Text(verbatim:deckText("上游项目", "Upstream Project")).font(.body.weight(.semibold))')
        else:
            title = json.dumps(en.replace('BCD','GLaDiOS'), ensure_ascii=False)
            data = data.replace(json.dumps(en,ensure_ascii=False), 'deckText(' + json.dumps(zh, ensure_ascii=False) + ', ' + title + ')')
    from option_catalog import preview_settings
    content = preview_settings(data, (app/'BCDSettingsLive.swift').read_text(),
                               (app/'Library.swift').read_text())
    sources[i]=obj/previewSettings.name
    write(sources[i],content.encode())
for folder in ('Core','App','Tests/Simulator'):
    sources += sorted((source/folder).rglob('*.swift'))
# The upstream simulator skips the first-run wizard. Exercise the actual
# pages against the offline services in Tests/Simulator/SetupPreview.swift.
wizard = (app/'BCDSetupView.swift').read_text()
rules = (app/'Onboarding.swift').read_text().split('// MARK: - Setup model')[0]
rules = rules.replace('MadeiraConfig.flag("MADEIRA_ONBOARDING")', 'true')
initial = '    @State private var jitPath: JITSetupPath?'
assert wizard.count(initial) == 1 and 'enum OnboardingRules' in rules
wizard = wizard.replace(initial, initial + ' = JITSetupPath(rawValue: UserDefaults.standard.string(forKey: "DeckSetupPath") ?? "")')
write(obj/'DeckWizard.swift', (rules + '\n' + wizard).encode())
sources.append(obj/'DeckWizard.swift')
menu = source/'App/Views/DeckSessionMenu.swift'
i = sources.index(menu)
register = '            source.pageShown(pages.last)'
text = menu.read_text()
assert text.count(register) == 1
sources[i] = obj/menu.name
write(sources[i], text.replace(register, register+'\n            DeckSessionWalk.start(model, focus)').encode())
if (source/'Tests/Simulator/PreviewData.swift').exists():
    f = sample/'BCDPreviewApp.swift'
    idx = sources.index(f)
    sources[idx]=obj/f.name
    text=f.read_text()
    root_tab = '        if tab == "settings" {'
    assert text.count(root_tab) == 1
    text = text.replace(root_tab, '''        if tab == "setup" {
            OnboardingView()
        } else if tab == "settings" {''')
    key='let sample = BCDStore.preview(empty: defaults.bool(forKey: "BCDEmpty"), actions: actions)'
    assert text.count(key)==1
    wrapper = 'BCDPreviewSettingsSection.over(root, focus: focus)'
    assert text.count(wrapper) == 1
    text = text.replace(wrapper, wrapper + '''
                .modifier(DeckInterfaceLocale())
                .overlay(alignment: .bottom) { DeckCloudPreview.shared.note }
                .onChange(of: DeckLanguage.current) { _, _ in DeckFixtures.refreshLanguage(store) }
                .modifier(DeckMemoryStartup(focus: focus,
                    ready: UserDefaults.standard.bool(forKey: "DeckMemoryStartup"),
                    granted: store.system.increasedMemoryLimit))''')
    # Let rotation tests follow the physical device like the library does.
    # A fixed preview geometry can leave the iPad keyboard turned on its own.
    orient = '                    orient()'
    assert text.count(orient) == 1
    text = text.replace(orient, '                    if UserDefaults.standard.string(forKey: "BCDOrientation") != "device" { orient() }')
    text=text.replace('                    lockOrientation()', '                    DeckFocusWalk.start(focus, store:store)\n                    lockOrientation()')
    write(sources[idx], text.replace(key,key+'\n        DeckFixtures.prepare(sample)').encode())
# Apply exactly the same label and attribution rules to the upstream
# fixtures as to the installed app. Leave the restored sources untouched.
with tempfile.TemporaryDirectory() as staging:
    copies = Path(staging)
    for fixture in sample.glob("*.swift"):
        current = next((f for f in sources if f.name == fixture.name), None)
        if current:
            shutil.copyfile(current, copies / current.name)
    for rows in brand_copy.scan(copies):
        file = copies / rows[0]["file"]
        data, count = brand_copy.rewrite(file.read_bytes(), rows)
        if count:
            idx = next(i for i, f in enumerate(sources) if f.name == file.name)
            sources[idx] = obj / file.name
            write(sources[idx], data)
extra = []
if opt.mac_session:
    add = runpy.run_path(str(source/'Tests/Simulator/mac_session.py'))['add']
    extra = add(source, app, obj, sources, write)
assert len({f.name for f in sources}) == len(sources)
outputs = {str(f):{'object':str(obj/(f.stem+'.o')), 'dependencies':str(obj/(f.stem+'.d')),
                  'swift-dependencies':str(obj/(f.stem+'.swiftdeps'))} for f in sources}
outputs[""] = {"swift-dependencies": str(obj/"main.swiftdeps")}
files = obj/'map.json'
write(files,json.dumps(outputs,indent=2).encode())
sdk=subprocess.check_output(['xcrun','--sdk','iphonesimulator','--show-sdk-path'], text=True).strip()
arch=os.uname().machine
common=['-target',f'{arch}-apple-ios18.0-simulator','-sdk',sdk,'-module-name','BCDPreview',
        '-I',source/'Runtime/Files/DeckCompression',
        '-module-cache-path',out/'modules']
invoke('xcrun','--sdk','iphonesimulator','swiftc',*common, '-swift-version','5','-enable-batch-mode','-j','8','-Onone',
       '-parse-as-library','-D','BCD_PREVIEW','-D','IDECK_PREVIEW',*extra,'-c',*(['-incremental'] if opt.incremental else []),
       '-output-file-map',files,'-emit-dependencies',*sources)
invoke('xcrun','--sdk','iphonesimulator','swiftc',*common,*[outputs[str(f)]['object'] for f in sources],'-larchive','-llzma',
       '-Xlinker','-headerpad','-Xlinker','0x800','-Xlinker','-rpath','-Xlinker','@executable_path/Frameworks','-o',binary)
info={
 'CFBundleIdentifier':name, 'CFBundleName':'GLaDiOS Preview', 'CFBundleDisplayName':'GLaDiOS',
 'CFBundleVersion':'1',**app_version.metadata(),'CFBundleExecutable':binary.name,
 'CFBundlePackageType':'APPL','MinimumOSVersion':'18.0','UIDeviceFamily':[1,2],
 'CFBundleDevelopmentRegion':'en','CFBundleSupportedPlatforms':['iPhoneSimulator'],
 'UIApplicationSceneManifest':{'UIApplicationSupportsMultipleScenes':False},'UILaunchScreen':{}
}
if opt.fex_profile != 'template':
    info['GLaDiOSFEXProfile'] = opt.fex_profile
    if opt.fex_profile.startswith('research-'):
        from translator import RESEARCH_SHA256
        info['GLaDiOSFEXSeries'] = RESEARCH_SHA256[opt.fex_profile.removeprefix('research-')]
# Use the app's actual window policy. A preview-only full-screen flag can
# make orientation tests pass even if iPadOS rejects turns in the IPA.
host_info = plistlib.loads((app/'Info.plist').read_bytes())
info.update({key: value for key, value in host_info.items()
             if key.startswith(('UISupportedInterfaceOrientations', 'UIRequiresFullScreen'))})
import game_files
game_files.documents(info)
compile_options(dist,app/'ConfigCatalog.generated.swift',preview=True)
assets=app/'Assets.xcassets'
stamp=max(f.stat().st_mtime for f in assets.rglob('*') if f.is_file())
partial=out/'assets-info.plist'
if not partial.is_file() or not (dist/'Assets.car').is_file() or (dist/'Assets.car').stat().st_mtime<stamp:
    invoke('xcrun','actool',assets,'--compile',dist,'--platform','iphonesimulator','--minimum-deployment-target','18.0',
           '--app-icon','AppIcon','--output-partial-info-plist',partial,'--target-device','ipad','--target-device','iphone')
info.update(plistlib.loads(partial.read_bytes()))
info['CFBundleLocalizations']=['en', 'zh-Hans']
write(dist/'Info.plist',plistlib.dumps(info))
from locale_resources import build_preview
build_preview(dist,sdk,arch,invoke)
shutil.copy2(app/'BCDThemes.json',dist/'BCDThemes.json')
(dist/'BCDLogo.png').unlink(missing_ok=True)
shutil.copy2(app/'Assets.xcassets/GLaDiOSMark.imageset/GLaDiOSMark.png',dist/'GLaDiOSMark.png')
for f in (out.parent/'preview-art').glob('*/*'):
    if not f.parent.name.isdecimal() or f.name not in preview['ART_FILES']:continue
    target = dist/'PreviewArt'/f.parent.name/f.name
    target.parent.mkdir(exist_ok=True,parents=True)
    write(target,f.read_bytes())
invoke('codesign','--force','--sign','-','--timestamp=none',dist)
print('Simulator',len(sources),'Swift sources, bundle',name, 'executable',binary.stat().st_size)

