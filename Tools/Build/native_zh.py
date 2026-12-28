"""Messages rendered outside of the normal SwiftUI localized-string pathway."""
def localize(read,files):
    # Record the two reviewed literals while applying each overlay. Subsequent
    # adapters still match the exact upstream Chinese text until final emission.
    pairs={}
    def remember(unit,zh,en):
        pairs.setdefault((unit+'.swift',zh),en)

    def render(unit, rows):
        s=read(unit)
        for source,target in rows.items():
            remember(unit,'"'+target+'"','"'+source+'"')
            key='"'+source+'"'
            if key not in s:raise ValueError(('Missing GLaDiOS native string',unit,source[:66]))
            s=s.replace(key,'"'+target+'"')
        files[unit]=s
    # The editor builds its headings from individual action names. Keep pad IDs,
    # keycodes, user-defined text and saved layout names independent of labels.
    render('BCDTouchLook', {
        "BCD's own": '默认外观', 'BCD light': '柔光',
        'Night': '夜色', 'Graphite': '石墨', 'Light': '浅色', 'Outline only': '仅轮廓',
        'Blue': '蓝色', 'Green': '绿色', 'Red': '红色', 'Amber': '琥珀色', 'White': '白色',
        'Solid colour': '纯色', 'Bright ring': '亮环', 'Soft': '柔和',
    })
    render('BCDSession', {'Paste': '粘贴'})
    # These headings are uppercased by the card before display. Translate
    # first so that the product name keeps its casing in Chinese.
    render('BCDAccounts', {
        'What BCD keeps': 'GLaDiOS 保存的内容',
    })
    render('BCDSettingsSections', {
        "BCD's log": 'GLaDiOS 运行日志',
        "Export BCD's log": '导出 GLaDiOS 运行日志',
    })
    # Recommended settings are concatenated into a single run of text.
    # Resolve each sentence before joining it or inserting game titles.
    render('BCDGamePage', {
        r"BCD's tested settings for \($0).": r"以下是 GLaDiOS 为《\($0)》测试的配置。",
        "BCD's standard settings, as no list for this game exists yet.": "这款游戏暂时没有专属推荐配置，默认采用 GLaDiOS 标准设置。",
        "This game uses them as they are.": "当前设置与推荐配置一致。",
        "This game's settings differ: your own changes, or an older list.": "当前设置与推荐配置不同，可能经过手动调整或沿用了旧版配置。",
        "There are no recommended settings for this game yet.": "这款游戏暂时没有推荐配置。",
        r"BCD's tested settings for \($0)": r"GLaDiOS 为《\($0)》测试的配置",
        "BCD's standard settings": "GLaDiOS 标准设置",
        r"\($0) replace this game's config and its switches. Your own changes to them are lost.": r"\($0)将替换游戏的配置和开关设置，你的修改会丢失。",
        "This game has no recommended settings yet, so its config is emptied.": "这款游戏暂时没有推荐配置，现有配置将被清空。",
    })
    render('BCDLiveStore', {
        r"Checking the files already there · \(done)%": r"正在检查现有文件 · \(done)%",
        r" · \(BCDFormat.bytes(Int64(clamping: progress.pcBytes))) so far": r" · 已传输 \(BCDFormat.bytes(Int64(clamping: progress.pcBytes)))",
        r"From Steam's servers (\(pc) stopped answering)": r"来自 Steam 服务器（\(pc) 已停止响应）",
        r"From \(pc) on this network\(sent)": r"来自局域网内的 \(pc)\(sent)",
        "From Steam's servers": "来自 Steam 服务器",
    })
    render('Library', {
        "The game did not start. Look in the diagnostic log, and make sure JIT is on.":
            "游戏未能启动。请查看诊断日志，并确认已开启 JIT。",
    })
    render('DockInstallers', {
        "Preparing this game's one-time installs…": "正在准备首次安装…",
        r"\nFailed: ": r"\n安装失败：",
        r"One-time install \(running) of \(max(results.total, running)): \(program) is running…":
            r"首次安装（第 \(running) 项，共 \(max(results.total, running)) 项）· 正在运行 \(program)…",
        r" (\(seconds / 60) min \(seconds % 60) s)": r"（\(seconds / 60) 分 \(seconds % 60) 秒）",
        r" (\(seconds / 60) min)\n": r"（\(seconds / 60) 分钟）\n",
        "If its window has stopped changing, the installer may be done but still open. Closing the session now leaves it unrecorded; Record as done under One-time installs can record it afterwards.":
            "如果窗口不再变化，安装程序可能已完成但尚未退出。现在结束会话不会记录结果。稍后可在「首次安装」中将其标记为已完成。",
        "This game's one-time installs are running…": "正在进行首次安装…",
    })
    render('BCDOrientation', {
        'Follow the device': '跟随设备', 'Landscape': '横屏',
        'Landscape, camera on the left': '横屏，摄像头在左侧',
        'Landscape, camera on the right': '横屏，摄像头在右侧',
        'As in Settings: ': '全局默认 · ',
    })
    # The HUD uses Text(verbatim:) to avoid localization work during sampling.
    render('BCDHUDCore', {'Cool': '凉爽', 'Warm': '温热', 'Hot': '发热', 'Too hot': '过热'})
    render('BCDTouchCore', {
        'Button ': '按键 ', 'Controller · ': '手柄 · ', 'D-pad up': '方向键上', 'D-pad down': '方向键下',
        'D-pad left': '方向键左', 'D-pad right': '方向键右', 'Left bumper': '左肩键', 'Right bumper': '右肩键',
        'Left trigger': '左扳机', 'Right trigger': '右扳机', 'Left stick': '左摇杆', 'Right stick': '右摇杆',
        'Left stick click': '按下左摇杆', 'Right stick click': '按下右摇杆',
        'Menu (Start)': '菜单键（Start）', 'View (Back)': '视图键（Back）', 'Nothing yet': '尚未绑定',
        'WASD stick': 'WASD 摇杆', 'Arrow-key stick': '方向键摇杆', 'Show keyboard': '显示键盘',
        'Left click': '鼠标左键', 'Right click': '鼠标右键', 'Middle click': '鼠标中键',
        'Scroll wheel up': '向上滚动', 'Scroll wheel down': '向下滚动',
        'Space bar': '空格键', 'Windows key': 'Windows 键', 'Left arrow': '向左键',
        'Up arrow': '向上键', 'Right arrow': '向右键', 'Down arrow': '向下键',
        r'Numpad \(vk - 0x60)': r'数字键盘 \(vk - 0x60)', 'Numpad ': '数字键盘 ', 'Key ': '按键 ',
    })
    render('BCDTouchEditor', {
        'Buttons': '按键', 'Shoulders': '肩键与扳机', 'Middle': '中央按键', 'Sticks': '摇杆',
        'F keys': '功能键', 'Common': '常用键', 'Letters': '字母', 'Numbers': '数字',
        'Arrows & navigation': '方向与导航', 'Symbols': '符号', 'Numpad': '数字键盘',
        r'\(chosen.count) selected': r'已选择 \(chosen.count) 个按键',
    })
    render('JITPairing',{
        'Waiting to pair with GLaDiOS':'正在等待与 GLaDiOS 配对',
        'Settings › Privacy & Security › Developer Mode':'设置 › 隐私与安全性 › 开发者模式',
        r'Your GLaDiOS pairing code: \(pin)':r'GLaDiOS 配对码  \(pin)',
        r'Type it in when Settings on this \(Self.deviceKind) asks for it':r'请在本机「设置」的配对窗口中输入',
        r'\(pin) is your GLaDiOS pairing code':r'GLaDiOS 配对码  \(pin)',
        r'Type it into Settings on your \(Self.deviceKind) to complete the pairing.':'请在本机「设置」中输入此配对码。',
        'Pairing complete':'配对成功',
        'Switch back to GLaDiOS to complete the JIT setup.':'请返回 GLaDiOS 完成 JIT 设置。',
        "GLaDiOS couldn't open a network port for pairing.":'无法打开配对端口。请检查本地网络权限。',
        "Time ran out before pairing finished. Start again when you're ready to go to Settings.":'配对超时。请重新配对，并立即前往系统「设置」。',
        "The pairing went through, but GLaDiOS couldn't store the pairing file.":'配对成功，但无法将配对信息存入钥匙串。请重试。',
        "Pairing didn't go through. Please start it again.":'配对未完成，请重新发起配对。',
        r"Pairing didn't go through: \($0)":r"配对未完成，请检查无线局域网后重试。\n\($0)",
        'Pairing needs Local Network access. Turn it on in Settings › Apps › GLaDiOS, then try again.':'请在「设置 › App › GLaDiOS」中允许访问本地网络，再试一次。',
        "GLaDiOS couldn't make itself visible on the local network. Turn on Wi-Fi if it's off, and try again.":'无法在本地网络上发布配对请求。请打开无线局域网并重试。',
        'iOS suspended GLaDiOS in the background before pairing was done. Start again, then head to Settings right away.':'系统已暂停后台配对。请重新发起配对，并立即打开系统「设置」。',
        'iOS ended the pairing while GLaDiOS was in the background. Please start it again.':'系统已结束后台配对。请返回 GLaDiOS 重新配对。',
        'GLaDiOS pairing':'GLaDiOS 配对'
    })
    render('BCDJIT',{
        'Open **Settings › Privacy & Security › Developer Mode**.':'打开**设置 › 隐私与安全性 › 开发者模式**。',
        'Scroll to the bottom and tap **Pair with BCD**. Keep Wi-Fi on.':'保持无线局域网开启，滑到页面底部，轻点**与 GLaDiOS 配对**。',
        'Come back here for the code.':'返回这里查看配对码。',
        'This copy of BCD gets only about 30 seconds in the background, so go to Settings right away.':'本次后台配对只有约 30 秒，请立即打开系统「设置」。',
        'Type this code in Settings when it asks for it:':'请在系统「设置」的配对窗口中输入下方配对码。',
        r'Code: \(pin.map(String.init).joined(separator: " "))':r'配对码 \(pin.map(String.init).joined(separator: " "))',
        r'Pairing complete for \(name).':r'已与 \(name) 配对。',
        'Stop pairing':'停止配对'
    })
    render('BackgroundRun',{
        'Your game is paused':'游戏已暂停',
        r'GLaDiOS kept it running for \(minutes) minutes in the background. Open GLaDiOS to carry on.':r'游戏已在后台运行 \(minutes) 分钟。请返回 GLaDiOS 继续游戏。'
    })
    render('SteamDownloadBackground',{
        r'Downloading \(name)':r'正在下载 \(name)',
        r'Downloading \(currentName)':r'正在下载 \(currentName)',
        'From Steam, in GLaDiOS':'GLaDiOS · Steam 下载',
        r'\(name) is ready':r'\(name) 已就绪',
        'Finished downloading from Steam. Open GLaDiOS to play.':'Steam 下载已完成。打开 GLaDiOS 即可开始游戏。',
        r"Couldn't download \(name)":r'\(name) 下载失败',
        'Steam download paused':'Steam 下载已暂停',
        'Open GLaDiOS again to resume it.':'请打开 GLaDiOS 继续下载。'
    })
    render('BCDContent/BCDContentBackground',{
        r'Downloading \(game)':r'正在下载 \(game)',
        r'From \(store), in GLaDiOS':r'GLaDiOS · \(store) 下载',
        r'\(game) is ready':r'\(game) 已就绪',
        r'Finished downloading from \(store). Open GLaDiOS to play.':r'\(store) 下载已完成。打开 GLaDiOS 即可开始游戏。',
        r"Couldn't download \(game)":r'\(game) 下载失败',
        'Download paused':'下载已暂停',
        'Open GLaDiOS again to resume it.':'请打开 GLaDiOS 继续下载。'
    })
    render('ExternalDrives',{
        r'Moving \(name)':r'正在移动 \(name)',
        r'\(Int(min(1, value) * 100))% · BCD':r'\(Int(min(1, value) * 100))% · GLaDiOS'
    })
    files['ExternalDrives']=read('ExternalDrives').replace('subtitle: "BCD"','subtitle: "GLaDiOS"')
    render('BCDOpenURL',{
        'Open a web page?':'打开网页？',
        r"\(game) wants to open a web page:\n\n\(shown(url))\n\nOpen shows it inside BCD, so the game keeps running.":r"\(game) 请求打开以下网页。\n\n\(shown(url))\n\n选择「打开」将在 GLaDiOS 内显示网页，游戏会继续运行。"
    })
    def actions(unit, labels):
        src=read(unit)
        for a,b in labels.items():
            remember(unit,'"'+b+'"','"'+a+'"')
            key='UIAlertAction(title: "'+a+'"'
            assert key in src,(unit,a)
            src=src.replace(key,'UIAlertAction(title: "'+b+'"')
        files[unit]=src
    actions('Library',{'Open':'打开','Open in Safari':'在 Safari 中打开','Copy link':'复制链接','Not now':'暂不打开'})
    actions('BCDControlShareLive',{'OK':'好'})
    render('BCDControlShareLive',{
        'The layout could not be saved as a file.':'无法将布局保存为文件。',
        'That file could not be read.':'无法读取这个文件。',
        'The layout was not added.':'未能添加布局。',
        'It uses something this BCD does not know. A newer BCD may have made it.':'布局包含当前版本不支持的控件。请更新 GLaDiOS 后重试。',
        'BCD could not save its layout list.':'无法保存布局列表。',
        'Layout added':'已添加布局'
    })
    render('BCDControlShareCore',{
        r'That file is too big to be a layout (the most is \(BCDControlShare.maxBytes / 1024) KB).':r'布局文件不能超过 \(BCDControlShare.maxBytes / 1024) KB。',
        'That file is not a BCD layout: it could not be read.':'无法将该文件读取为 GLaDiOS 布局。',
        'That file is not a BCD layout.':'文件格式不符合 GLaDiOS 布局要求。',
        r'That layout was made by a newer BCD (format \(v)). Update BCD to read it.':r'该布局使用新版格式（\(v)），请更新 GLaDiOS 后重试。',
        'That layout has no controls.':'这个布局中没有控件。',
        r'That layout has \(n) controls; BCD reads at most \(BCDControlShare.maxControls).':r'布局包含 \(n) 个控件，最多支持 \(BCDControlShare.maxControls) 个。',
        r'Control \(i + 1) of that layout is not valid (\(why)).':r'第 \(i + 1) 个控件无效（\(why)）。',
        r'Added \u{201C}\(name)\u{201D}, \(parsed.count) control\(parsed.count == 1 ? "" : "s")':r'已添加「\(name)」，共 \(parsed.count) 个控件',
        r', made for \($0)':r'，适用于 \($0)',
        'not an object':'应为对象','an unexpected value':'值无效'
    })
    render('BCDComponents',{
        "Add a comment if you like: what happened, what the log can't show (low FPS and ":'可以补充说明发生了什么，例如掉帧或卡顿出现在',
        "where, a stutter, what was on screen). Please don't write personal details.":'哪个位置、当时屏幕上显示了什么。请勿填写个人信息。',
        r'\n\nYou took a screenshot during this session. ':r'\n\n你在本次游戏中截了图。',
        'Add a comment':'添加说明','Comment (optional)':'补充说明（选填）'
    })
    actions('BCDComponents',{'Cancel':'取消','Send':'发送','Send with the screenshot':'连同截图一起发送'})
    render('BCDHelpCore',{
        'The debug run closed BCD':'调试时 GLaDiOS 已退出','Debug run finished':'调试结束',
        r'BCD was closed during the debug run of \(run.title)\(about(run)).':r'调试 \(run.title)\(about(run)) 时，GLaDiOS 已退出。',
        r'The debug run of \(run.title)\(about(run)) is over.':r'\(run.title)\(about(run)) 的调试已结束。',
        r' Its log has the detail you asked for, and a performance trace.\n\nSend the log with your notes? ':r'日志包含所选的调试信息和性能跟踪数据。\n\n要向上游项目发送日志和补充说明吗？',
        'Folder paths, names and addresses are removed on this device first. Nothing is sent unless you choose Send.':'设备会先移除文件路径、名称和地址。只有选择「发送」才会提交。'
    })
    actions('BCDHelpLive',{'Send log':'发送日志'})
    files['BCDHelpLive']=read('BCDHelpLive').replace('log == nil ? "OK" : "Not now"','log == nil ? "好" : "暂不发送"')
    def rewrite(unit,start,stop,body):
        text=read(unit); i=text.index(start); j=text.index(stop,i+len(start))
        files[unit]=text[:i]+body+text[j:]
    rewrite('BCDSessionCore','    var heading: String { "The last session closed unexpectedly"', '\n}\n\nenum BCDCrashRules', r'''    var heading: String { "上一次游戏会话意外结束" }
    var message: String {
        let consent = "\n\n可以添加说明并将日志发送给上游项目，协助查找原因。发送前会在设备上移除文件路径、用户名、电子邮件和 IP 地址。"
        if background, let seconds, seconds < BCDCrashRules.shortStart {
            return deckText("轻点「开始游戏」\(seconds) 秒后，GLaDiOS 切到了后台。当时 \(title) 还在启动，系统可能会暂停或关闭游戏。请留在 GLaDiOS，直到出现游戏画面。如果需要切换应用登录或启用 JIT，完成后请返回并再次轻点「开始游戏」。",
                            "GLaDiOS moved to the background \(seconds) second\(seconds == 1 ? "" : "s") after you tapped Play. \(title) was still starting, so the system may have paused or closed it. Stay in GLaDiOS until the game appears. If you switch apps to sign in or enable JIT, return here and tap Play again.") + consent
        }
        let played = minutes < 1 ? "" : "约 \(minutes) 分钟"
        if background {
            return "\(title) 运行\(played)后，GLaDiOS 在后台退出。内存不足或从多任务界面手动关闭都可能出现这种情况。游玩时请尽量让 GLaDiOS 保持在前台。" + consent
        }
        return "\(title) 运行\(played)时，GLaDiOS 已退出。" + consent
    }''')
    render('BCDSessionRecorderLive',{'the Windows desktop':'Windows 桌面','Log sent':'日志已发送',
        'The log was not sent':'日志发送失败',r'\n\nQuote this code when you report the problem.':r'\n\n反馈问题时请附上此代码。'})
    actions('BCDSessionRecorderLive',{'OK':'好','Send log':'发送日志','Not now':'暂不发送',"Don't ask again":'不再询问','Copy code':'复制代码'})
    render('BCDSessionCore',{
        'a game':'游戏',
        'A small copy of the picture (about 100 KB) is sent as it is: BCD cannot take anything out of it. Leave it out if the game shows your name or an account.':'截图会缩小至约 100 KB 后直接发送，内容不会打码。如画面中有姓名或账户信息，请勿附上截图。'
    })
    render('BCDControlShareCore',{r'\(key) is not a number':r'\(key) 应为数字',
        r'\(key) is out of range':r'\(key) 超出范围','scale is not a number':'缩放比例应为数字',
        'scale is out of range':'缩放比例超出范围','no action':'缺少操作','nested too deep':'嵌套层级过多',
        'too many fields':'字段过多','a field name is too long':'字段名称过长','a list is too long':'列表过长','a number is not finite':'数值无效'})
    render('LogUpload',{
        r'Sent. Your code: \(code)':r'已发送，反馈代码为 \(code)',
        r'Only the \(LogUpload.listed) newest logs can be sent.':r'只能发送最近 \(LogUpload.listed) 份日志。',
        r'The compressed log is \(n >> 20) MB; the limit is \(LogUpload.maxPacked >> 20) MB.':r'日志压缩后为 \(n >> 20) MB，超过 \(LogUpload.maxPacked >> 20) MB 的限制。',
        r'The server refused it (\(status)\(why.isEmpty ? "" : ": " + why)).':r'服务器拒绝了请求（\(status)\(why.isEmpty ? "" : "，" + why)）。',
        'The server did not answer with a code.':'服务器未返回反馈代码。',
        'The screenshot was not sent: the picture could not be read.':'无法读取图片，截图未发送。',
        'The screenshot was not sent: it is too large even made small.':'截图缩小后仍超过大小限制，未能发送。',
        r'The screenshot did not go: \(error.localizedDescription)':r'截图发送失败。\n\(error.localizedDescription)',
        'The screenshot did not go: the server does not take pictures yet.':'服务器尚不接受图片，截图未发送。',
        r'The screenshot did not go (\(status)\((body["error"] as? String).map { ": " + $0 } ?? "")).':r'截图发送失败（\(status)\((body["error"] as? String).map { "，" + $0 } ?? "")）。',
        'The screenshot went too.':'截图已一并发送。'
    })
    render('JITBuiltInHost',{
        'Built-in JIT works only on a real device, not in the simulator.':'内置 JIT 仅支持真机。',
        'iOS 26 or later is needed for Built-in JIT.':'内置 JIT 需要 iOS 26 或更高版本。',
        "Built-in JIT can't be used on this device.":'此设备无法使用内置 JIT。',
        'This copy of BCD has no JIT helper. Install BCD again, and if your sideloader asks about app extensions, keep them.':'当前安装缺少 JIT 助手。请重新签名安装 GLaDiOS，并保留应用扩展。',
        "The JIT helper can't start: iOS is missing the extension API it relies on.":'系统缺少所需的扩展接口，JIT 助手无法启动。',
        r"iOS couldn't find BCD's JIT helper (\(identifier)): \(error.localizedDescription) Install BCD again to fix this.":r'找不到 JIT 助手（\(identifier)）。请检查扩展签名并重新安装 GLaDiOS。\n\(error.localizedDescription)',
        "BCD couldn't package the request for its JIT helper.":'无法为 JIT 助手生成请求。',
        'no reason given':'系统未提供原因',
        r"The JIT helper's request was canceled: \(message)":r'JIT 助手请求已取消。\n\(message)',
        'The JIT helper quit without warning. Give it another try.':'JIT 助手意外退出，请重试。',
        "The JIT helper couldn't be started. Install BCD again, and if your sideloader asks about app extensions, keep them.":'无法启动 JIT 助手。请重新安装 GLaDiOS，并保留应用扩展。',
        'The JIT helper ended without sending a result.':'JIT 助手已结束，但没有返回结果。'
    })
    rewrite("EntitlementChecker","    static let notDebuggableMessage =", "\n}", '''    static let notDebuggableMessage = "此版本缺少调试权限（get-task-allow），无法开启 JIT。请使用开发证书通过 Xcode 或兼容的自签工具重新签名安装，并保留应用扩展。"''')
    render('BCDControlShareCore',{'a text is too long':'文本过长'})
    render("BCDPerfTraceCore",{
        r"\(Int((Double(seconds) / 60).rounded())) minutes":r"\(Int((Double(seconds) / 60).rounded())) 分钟",
        r"\(seconds) seconds":r"\(seconds) 秒",
        r"A performance trace of \(span) (one line a second: frame rate, CPU, memory, heat) goes with it.":r"日志会附带 \(span) 的性能记录，每秒采集一次帧率、CPU、内存和温度状态。"
    })
    render("StikJITHelper",{
        "This copy of BCD is missing its JIT script. Install BCD again to restore it.":"缺少 JIT 脚本，请重新安装 GLaDiOS。",
        "BCD couldn't build the link that opens StikDebug.":"无法生成用于打开 StikDebug 的链接。",
        "StikDebug couldn't be opened. Install it, or set up Built-in StikJIT instead.":"无法打开 StikDebug。请安装该应用，或选择内置 JIT。",
        "After 90 seconds, StikDebug still hadn't attached to BCD. Make sure StikDebug has a pairing file and LocalDevVPN is connected, then try again.":"等待 StikDebug 连接已超过 90 秒。请检查配对文件及本地 VPN 后重试。"
    })
    render('JITSetup',{'Built-in StikJIT':'内置 JIT'})
    s=read("JITSetup")
    s=s.replace('status = response.success ? response.message : nil','status = response.success ? "设备连接和开发者磁盘映像已就绪。" : nil',1)
    s=s.replace('self?.status = response.success ? response.message : nil','self?.status = response.success ? "已清除开发者磁盘映像缓存。" : nil',1)
    files["JITSetup"]=s

    # UIKit, setup, VoiceOver and LocalizedStringKey call sites have different
    # resolution rules. Resolve the reviewed copies at build time, leaving
    # non-display identifiers, filenames and connection error probes alone.
    import json
    from pathlib import Path
    directory=Path(__file__).resolve().parents[1]/"Localization"
    entries=json.loads((directory/"Direct.json").read_text())
    for table in ("Additional.json","Settings.json","Session.json"):
        for unit,rows in json.loads((directory/table).read_text()).items():
            batch=entries.setdefault(unit,{})
            assert not batch.keys() & rows.keys(), (unit,batch.keys() & rows.keys())
            batch.update(rows)
    for unit,translations in entries.items():
        source=read(unit)
        for old,new in sorted(translations.items(),key=lambda item:-len(item[0])):
            remember(unit,new,old)
            if old not in source: raise ValueError(("Direct localization changed",unit,old[:52]))
            # Only English plural and singular strings can disappear.
            delta=old.count("\\(")-new.count("\\(")
            assert delta in {0,1,2} and old!=new and old.startswith('"') and new.startswith('"')
            if delta:
                assert ' == 1 ? "" : "s"' in old
                if delta==2: assert ' == 1 ? "copy" : "copies"' in old
            source=source.replace(old,new)
        files[unit]=source
    return pairs
