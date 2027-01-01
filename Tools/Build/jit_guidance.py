"""JIT settings, manual attach, Play, and connection recovery use the same owner."""
def integrate(replace):
    def setup(old,new):replace("JITSetup",old,new)
    # Leave the existing shortcut preference alone. Even an old "done"
    # callback must not take over a user-managed VPN during game launch.
    replace('JITNetwork', 'enabled && JITShortcutFile.supported && getenv("LC_HOME_PATH") == nil && LocalDevVPN.isInstalled',
            'enabled && !DeckJITNetwork.shared.thirdParty && JITShortcutFile.supported && getenv("LC_HOME_PATH") == nil && LocalDevVPN.isInstalled')
    replace('JITNetwork', 'guard let input = pending else { completion(); return }',
            'guard let input = pending, !DeckJITNetwork.shared.thirdParty else { completion(); return }')
    replace('BCDJITLive', '        if state.localRouteDetected, probe == .notRun { testConnection() }',
            '        if !DeckJITNetwork.shared.thirdParty, state.localRouteDetected, probe == .notRun { testConnection() }')
    replace('BCDJITLive', '        next.localRouteDetected = LoopbackProbe.vpnInterfaceUp',
            '''        if DeckJITNetwork.shared.thirdParty {
            probeRequest = nil
            probe = .notRun
        }
        next.localRouteDetected = !DeckJITNetwork.shared.thirdParty && LoopbackProbe.vpnInterfaceUp''')
    replace('BCDJITLive', '        guard probe != .checking else { return }',
            '        guard !DeckJITNetwork.shared.thirdParty, probe != .checking else { return }')
    # Do not start a failing helper if the phone didn't even answer and no
    # local route or container could still provide the requested transport.
    setup('''            enableBuiltIn(loopbackAnswered: loopbackAnswered) { [weak self] result in''',
'''            if !loopbackAnswered, !LoopbackProbe.vpnInterfaceUp, getenv("LC_HOME_PATH") == nil,
               !WireGuardLoopback.shared.enabled {
                connectionProblem = .vpn
                let message = ConnectionProblem.vpn.message
                status = nil
                error = message
                completion(.failure(NSError(domain:"GLaDiOSVPN",code:2,
                    userInfo:[NSLocalizedDescriptionKey:message])))
                return
            }
            enableBuiltIn(loopbackAnswered: loopbackAnswered) { [weak self] result in''')
    setup('    func prepareBuiltIn() {','''    /// One-shot "use built-in" must not alter the selected JIT provider.
    func explicitBuiltIn() {
        guard !busy, !StikJITHelper.ready else {return}
        let network=DeckJITNetwork.shared
        guard network.managesBuiltIn, SigningStatus.current.debuggable else {
            if !SigningStatus.current.debuggable { error=SigningStatus.notDebuggableMessage;return }
            enableBuiltIn()
            return
        }
        busy=true
        error=nil
        connectionProblem=nil
        status="正在连接本机 VPN…"
        network.prepare(.manual,then:{
            self.enableBuiltIn(loopbackAnswered:true) { result in
                self.busy=false
                switch result {
                case .success:network.attached(forPlay:false)
                case .failure:network.finish(reason:"manual.failed")
                }
            }
        }, stopped: self.connectionStopped)
    }

    private func connectionStopped(_ message:String) {
        busy=false
        status=nil
        error=message
        connectionProblem = .vpn
    }

    func prepareBuiltIn() {''')
    setup('''        status = "正在检查设备连接并准备开发者磁盘映像…"
        _ = WireGuardLoopback.shared.ensure()''','''        let network=DeckJITNetwork.shared
        if network.thirdParty || (network.managesBuiltIn && !network.connected && !StikJITHelper.ready && !LoopbackProbe.vpnInterfaceUp) {
            status="正在为配置检查连接本机 VPN…"
            network.prepare(.check,then:{
                self.checkDevice(pairing:pairing,release:true)
            },stopped:self.connectionStopped)
            return
        }
        checkDevice(pairing:pairing,release:false)
    }

    private func checkDevice(pairing:Data,release:Bool) {
        status = "正在检查设备连接并准备开发者磁盘映像…"
        _ = WireGuardLoopback.shared.ensure()''')
    setup('''        MadeiraBuiltInJIT.send(.prepare(pairingData: pairing)) { [weak self] result in
            guard let self else { return }''','''        MadeiraBuiltInJIT.send(.prepare(pairingData: pairing)) { [weak self] result in
            if release { DeckJITNetwork.shared.finish(reason:"check.finished") }
            guard let self else { return }''')
    replace("BCDJITLive",'func enableWithBuiltIn() { JITCoordinator.shared.enableBuiltIn() }',
        'func enableWithBuiltIn() { JITCoordinator.shared.explicitBuiltIn() }')
    replace("BCDLiveFrontEnd",'jit.connectionProblem.flatMap { library.error == $0.message ? $0 : nil }',
        'jit.connectionProblem.flatMap { library.error != nil && (library.error == $0.message || library.error == jit.error) ? $0 : nil }')
    setup('''        if JITNetworkShortcut.shared.canStart {
            Button("运行 JIT 快捷指令")''','''        if problem != .pairing && DeckJITNetwork.shared.embedded {
            let link = DeckJITNetwork.shared
            if !link.conflict && !link.busy && !link.connected {
                Button(link.configured ? "连接 VPN 并重试" : "允许 VPN 并重试") {
                    dismiss()
                    if link.managesPlay, let retry {retry()}
                    else {link.manual(true,then:retry)}
                }
            }
            Button("查看 JIT 设置") { dismiss(); JITCoordinator.shared.showSetup = true }
        } else if problem != .pairing && JITNetworkShortcut.shared.canStart {
            Button("运行 JIT 快捷指令")''')
    # A device with no local transport needs a way to set one up. Apple's
    # redownload page is only relevant after choosing LocalDevVPN.
    setup('''        } else {
            Button(LocalDevVPN.actionTitle)''','''        } else if problem != .pairing && (DeckJITNetwork.shared.thirdParty || !LocalDevVPN.isInstalled) {
            Button("查看 JIT 设置") { dismiss(); JITCoordinator.shared.showSetup = true }
        } else if problem != .pairing {
            Button(LocalDevVPN.actionTitle)''')
    replace("BCDLiveFrontEnd",'''                if JITNetworkShortcut.shared.canStart {
                    actions.append(item("shortcut", "Run the JIT shortcut")''','''                if problem != .pairing && DeckJITNetwork.shared.embedded {
                    let link=DeckJITNetwork.shared
                    if !link.conflict && !link.connected && !link.busy {
                        actions.append(item("vpn", "连接 VPN 并重试") {
                            dismiss()
                            if link.managesPlay { enableJIT() }
                            else { link.manual(true,then:enableJIT) }
                        })
                    }
                    actions.append(item("help","查看 JIT 设置") { dismiss();jit.showSetup=true })
                } else if problem != .pairing && JITNetworkShortcut.shared.canStart {
                    actions.append(item("shortcut", "Run the JIT shortcut")''')
    replace("BCDLiveFrontEnd",'''                } else {
                    actions.append(item("vpn", LocalDevVPN.actionTitle)''','''                } else if problem != .pairing && (DeckJITNetwork.shared.thirdParty || !LocalDevVPN.isInstalled) {
                    actions.append(item("help","查看 JIT 设置") { dismiss();jit.showSetup=true })
                } else if problem != .pairing {
                    actions.append(item("vpn", LocalDevVPN.actionTitle)''')


    def jit(a,b):replace("BCDJIT",a,b)
    jit('                if state.shortcutAvailable || state.shortcutOn { shortcutCard }',
        '                if !gameLink.thirdParty && (state.shortcutAvailable || state.shortcutOn) { shortcutCard }')
    jit('            Text(BCDJITRules.builtInBlock(platform) == nil',
        '''            if state.wireGuardAvailable || gameLink.thirdParty {
                DeckThirdPartyControl(active:gameLink.thirdParty, builtIn:state.resolved == .builtIn, wireGuard:state.wireGuardOn,
                    blocked:state.busy || state.probe == .checking, prefix:Self.prefix, refresh:backend.refresh)
            }
            if !gameLink.thirdParty { standardVPNControls }
        }
    }

    @ViewBuilder private var standardVPNControls: some View {
        Group {
            Text(BCDJITRules.builtInBlock(platform) == nil''')
    jit('        let connectionTestPassed = state.probe == .answered',
        '        let connectionTestPassed = gameLink.thirdParty ? gameLink.connected : state.probe == .answered')
    # A paired phone without a tunnel should see its setup options before
    # re-pairing or a disabled automatic switch. Keep the card in place
    # while the user enables WireGuard and shares the configuration.
    jit(r'ForEach(state.fixes, id: \.self) { fix in fixButton(fix) }',
        r'ForEach(state.fixes.filter { !showConnectionFirst || $0 != .connectVPN }, id: \.self) { fix in fixButton(fix) }')
    jit('    private var automaticPlay: Bool {','''    @State private var connectionHelp = false
    private var showConnectionFirst: Bool {
        if gameLink.thirdParty { return true }
        return state.resolved == .builtIn && state.pairingFile != .none && state.wireGuardAvailable &&
        !state.embeddedVPN && state.localDevVPNInstalled == false && !state.localRouteDetected &&
        !gameLink.connected && !gameLink.conflict && state.now != .on && state.now != .impossible
    }
    private var pairingActive:Bool {
        switch state.pairing {
        case .waiting, .code:return true
        default:return false
        }
    }
    private var prompt: DeckJITPrompt {
        gameLink.prompt(builtIn:state.resolved == .builtIn,paired:state.pairingFile != .none,waiting:state.busy)
    }
    private func requestJIT() {
        switch prompt {
        case .busy: break
        case .enable,.connectAutomatically: backend.enableJIT()
        case .connectOnce: gameLink.manual(true) { backend.enableJIT() }
        case .pair: guide=BCDJITRules.canPairOnDevice(platform) ? .pairHere : .pairingFile
                    connectionHelp.toggle()
        case .needsVPN: connectionHelp.toggle()
        case .occupied:gameLink.refresh(); connectionHelp.toggle()
        }
    }
    private var automaticPlay: Bool {''')
    jit('''                BCDSectionKit.ActionButton(title: state.busy ? "正在启用 JIT…" : "启用 JIT", symbol: state.busy ? "hourglass" : "bolt.fill",
                                           kind: .primary, fill: true, id: Self.prefix + "enable",
                                           enabled: !state.busy) { backend.enableJIT() }''','''                if showConnectionFirst && !state.wireGuardOn && prompt == .needsVPN {
                    BCDSectionKit.Note(text:"此设备已配对。可安装 WireGuard，打开「WireGuard 环回连接」，再将本机配置共享给 WireGuard。也可使用以前下载过的 LocalDevVPN。",symbol:"network")
                    BCDSectionKit.ActionButton(title:"获取 WireGuard",symbol:"arrow.down.app",kind:.outline,
                        fill:true,id:Self.prefix+"wg.get") { openURL(BCDJITLinks.wireGuardApp) }
                } else if let note=prompt.note {
                    BCDSectionKit.Note(text:note, symbol:"network", tone:prompt == .occupied ? .warn : .info)
                }
                BCDSectionKit.ActionButton(title: prompt == .busy ? (gameLink.busy ? gameLink.phase.title : "正在开启 JIT…") : prompt.title,
                    symbol:prompt == .busy ? "hourglass" : "bolt.fill",kind:.primary,fill:true,id:Self.prefix+"enable",
                    enabled:prompt != .busy) { requestJIT() }
                if connectionHelp {
                    switch prompt {
                    case .pair:
                        if BCDJITRules.canPairOnDevice(platform) {
                            BCDSectionKit.Note(text:"请保持 Wi-Fi 开启。开始配对后，前往「设置 › 隐私与安全性 › 开发者模式」，选择与 GLaDiOS 配对，并在系统弹窗输入顶部的配对码。",symbol:"iphone.radiowaves.left.and.right")
                            BCDSectionKit.ActionButton(title:"开始配对",symbol:"link",fill:true,id:Self.prefix+"help.pair",
                                enabled:!pairingActive) {backend.startPairing()}
                        }
                        BCDSectionKit.ActionButton(title:"导入本机配对文件",symbol:"doc.badge.plus", fill:true,id:Self.prefix+"help.import",
                            enabled:!pairingActive) {importError=nil; importing=true}
                    case .needsVPN:
                        BCDSectionKit.Note(text:"请先在 LocalDevVPN 中允许添加配置并连接。使用 WireGuard 时，请导入本页生成的本机配置并在 WireGuard 中打开。返回此页后再开启 JIT。",symbol:"network")
                    case .occupied:
                        BCDSectionKit.Note(text:"在系统「设置 › VPN」中检查正在使用的连接。若有工作或个人 VPN，请自行决定是否暂停。返回 GLaDiOS 会重新检查。",symbol:"checkmark.shield")
                    default:EmptyView()
                    }
                }''')
    jit('detail: "轻点“开始游戏”时，GLaDiOS 会为游戏准备 JIT 内存。"',
        'detail: gameLink.connected && automaticPlay ? "请尽快点「开始游戏」。代码区准备好后，GLaDiOS 会自动断开本机 VPN。" : "轻点「开始游戏」时，GLaDiOS 会为游戏准备 JIT 内存。"')
    jit('detail: "可在此开启，或直接点“开始游戏”，GLaDiOS 会在启动前自动开启 JIT。"',
        'detail: prompt == .enable ? "可在此开启，或直接点「开始游戏」。" : nil')
    jit('detail: "可能会短暂打开其他应用，随后自动返回。"',
        'detail: gameLink.embedded || gameLink.thirdParty ? "请保持在 GLaDiOS 内，等待本机连接完成。" : "可能会短暂打开其他应用，随后自动返回。"')

    jit('''            let pairingActive: Bool = {
                switch state.pairing {
                case .waiting, .code: return true
                default: return false
                }
            }()
''','')
