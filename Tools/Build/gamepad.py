# SPDX-License-Identifier: GPL-3.0-only
"""Adapt the app-side controller publisher. No prebuilt Wine module changes."""
from pathlib import Path
import shutil


def install_native(app):
    # Both files are compiled by the app target. Never patch an input archive.
    folder = app / 'Winios'
    header = Path(__file__).resolve().parents[2] / 'Runtime/Input/DeckPadChange.h'

    def change(name, old, new):
        source = folder / name
        text = source.read_text()
        if source.is_symlink() or text.count(old) != 1:
            raise ValueError('Unexpected gamepad integration point in ' + name)
        source.write_text(text.replace(old, new))

    if (folder / header.name).exists():
        raise ValueError('Unexpected gamepad header')
    shutil.copyfile(header, folder / header.name)
    change('WiniosGamepad.c', '#include "WiniosGamepad.h"',
           '''#include "WiniosGamepad.h"
#include "DeckPadChange.h"
_Atomic(unsigned) ideck_pad_changed;''')
    for pad in ['pads[index]', 'hidpad']:
        change('WiniosGamepad.c', f'        {pad} = next;',
               f'''        int edge = next.connected != {pad}.connected;
        {pad} = next;
        if (edge) atomic_store_explicit(&ideck_pad_changed, 1, memory_order_release);''')
    change('Winios.m', '#include "Winios.h"', '#include "Winios.h"\n#include "DeckPadChange.h"')
    change('Winios.m', '    return winios_drain_input();',
           '''    int notified = ideck_post_pad_change();
    return winios_drain_input() || notified;''')


def integrate(read, files, replace, section):
    pad = 'GamepadInput'
    live = 'BCDGamePageLive'
    section(pad, '    // XInput leaves dead zones to the game.', '    private func sample() {', '')
    section(pad, '                let buttons: [(GCControllerButtonInput?, UInt16)]', '                if stickDiagLeft[i]',
            '''                let input = GamepadSample.physical(pad)
                state.buttons = input.buttons
                state.left_trigger = input.lt; state.right_trigger = input.rt
                state.lx = input.lx; state.ly = input.ly
                state.rx = input.rx; state.ry = input.ry
''')
    # Keep keyboard-only player 1 off both APIs also when sampling is
    # suspended or the library menu takes input. Touch can still opt in.
    replace(pad, '''                        guard touchConnected else {
                            winios_gamepad_set_state(Int32(i), nil)
                            if hid { winios_hidpad_set_state(nil) }
                            continue
                        }
''', '')
    replace(pad, '            if active && i == touchSlot && touchConnected {',
            '''            if i == 0, keyboardMouse != nil, !touchConnected {
                winios_gamepad_set_state(0, nil)
                if hid { winios_hidpad_set_state(nil) }
                continue
            }
            if active && i == touchSlot && touchConnected {''')
    # Respect explicit per-game opt-out and leave games using keys untouched.
    replace(live, '        if GamepadInput.keyboardMouseAvailable {',
            '''        if GamepadInput.enabled && entry.controllerMode != "keys" {
            let defaultSlot = GamepadInput.optIn("MADEIRA_PAD_EARLY_SLOT")
            let reserve = profile.get("env.MADEIRA_PAD_EARLY_SLOT").map { $0 == "1" } ?? defaultSlot
            settings.append(Self.toggle("deckEarlyPad", "启动时预留玩家 1 手柄", reserve, default: defaultSlot,
                note: "游戏只在启动时查找手柄时可开启。未接手柄时也会显示一个空闲手柄，可能改变按键提示。下次启动生效。"))
        }
        if GamepadInput.keyboardMouseAvailable {''')
    replace(live, '        case "padauto":',
            '''        case "deckEarlyPad":
            let inherited = GamepadInput.optIn("MADEIRA_PAD_EARLY_SLOT")
            setLine(game, "env.MADEIRA_PAD_EARLY_SLOT", on == inherited ? "" : (on ? "1" : "0"))
        case "padauto":''')
    section(pad, '    /// Publish player 1 before the game looks', '    /// ml2100: how player 1 reaches Windows,',
            '''    /// Finish publishing the launch roster, API and optional reservation
    /// before starting Wine. Some games never perform a second scan.
    @MainActor func reserveSessionSlot(touchControls: Bool) {
        guard Self.enabled else { return }
        let reserve = MadeiraConfig.gameValue("env.MADEIRA_PAD_EARLY_SLOT").map { $0 == "1" }
            ?? Self.optIn("MADEIRA_PAD_EARLY_SLOT")
        let early = reserve && LibraryModel.shared.controllerMode != "keys"
        queue.sync {
            touchState.reserved = early
            sample()
        }
        if early { LogStore.shared.log("[xinput] slot=0 reserved for this session") }
    }

''')
    replace(pad, '    @MainActor func beginPadSession() {',
            '''    @MainActor func beginPadSession() {
        // The JIT transition can race a connection notification. Take a fresh
        // main-thread snapshot even when periodic profile checks are disabled.
        start()
        if Self.enabled { controllersChanged(launch: true) }''')
    section(pad, '        // Player 1 is the first paired extended gamepad,', '        let sony =',
            '''        // The user may have reassigned players. Resolve the HID
        // identity from the same slot that supplies input and rumble.
        let first = queue.sync { controllers[0] }
''')
    replace(pad, 'MadeiraConfig.gameValue("env.MADEIRA_HIDPAD_XINPUT") == "1" || Self.optIn("MADEIRA_HIDPAD_XINPUT")',
            '(MadeiraConfig.gameValue("env.MADEIRA_HIDPAD_XINPUT").map { $0 == "1" } ?? Self.optIn("MADEIRA_HIDPAD_XINPUT"))')
    # Route notifications through the same queue as ordinary button samples.
    replace(pad, '    @MainActor private var profileTimer: Timer?',
            '''    @MainActor private var profileTimer: Timer?
    private typealias Roster = DeckPadRoster<GCController, GCExtendedGamepad>
    @MainActor private var roster = Roster()
    @MainActor private var hubBeforeMac: Bool?
    @MainActor private var settling: Task<Void, Never>?''')
    section(pad, '        for name in [Notification.Name.GCControllerDidConnect,', '        for name in [UIApplication.willResignActiveNotification,',
            '''        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect, .GCControllerDidBecomeCurrent] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let pad = note.object as? GCController
                MainActor.assumeIsolated {
                    self?.controllersChanged(joining: name == .GCControllerDidConnect ? pad : nil,
                                             leaving: name == .GCControllerDidDisconnect ? pad : nil)
                }
            })
        }
''')
    replace(pad, 'MainActor.assumeIsolated { self?.refreshControllers() }',
            'MainActor.assumeIsolated { self?.controllersChanged() }')
    replace(pad, '        refreshControllers()\n        setActive(', '        controllersChanged()\n        setActive(')
    replace(pad, 'self?.recheckProfiles()', 'self?.refreshControllers()')
    section(pad, '    /// madeira-bcd (Madeira #517): the 2 s look.', '    /// The slots whose controller is live',
            '''    // A Mac game can install its own GameController callbacks. Relinquish
    // both the profile and element handlers before guest initialization. Never
    // let a late Windows refresh overwrite a game's handlers during play.
    @MainActor func beginMacSession() {
        guard hubBeforeMac == nil else { return }
        let hub = BCDControllerHub.shared
        hubBeforeMac = hub.isOn
        hub.setOn(false)
        settling?.cancel()
        guard Self.enabled else { return }
        publishControllers([])
        queue.sync {} // Finish detaching before the guest can install handlers.
        for entry in roster.entries where entry.device.handlerQueue === queue {
            entry.device.handlerQueue = .main
        }
        roster = Roster()
    }

    @MainActor func endMacSession() {
        guard let restore = hubBeforeMac else { return }
        hubBeforeMac = nil
        BCDControllerHub.shared.setOn(restore)
        if Self.enabled { controllersChanged() }
    }

    @MainActor private func controllersChanged(joining: GCController? = nil, leaving: GCController? = nil,
                                              launch: Bool = false) {
        guard hubBeforeMac == nil else { return }
        settling?.cancel()
        refreshControllers(joining: joining, leaving: leaving, launch: launch)
        // A short, cancellable burst covers delayed profiles, Bluetooth wake
        // and rapid unplug/replug. Reuse the existing slow check after that.
        settling = Task { @MainActor [weak self] in
            for delay in [120, 360, 1020] {
                do { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) }
                catch { return }
                guard !Task.isCancelled else { return }
                self?.refreshControllers()
            }
        }
    }

''')
    section(pad, '    @MainActor private func refreshControllers() {', '        SystemGestures.apply(live.map',
            '''    @MainActor private func refreshControllers(joining: GCController? = nil, leaving: GCController? = nil,
                                              launch: Bool = false) {
        guard hubBeforeMac == nil else { return }
        let changes = roster.reconcile(GCController.controllers(), joining: joining, leaving: leaving,
                                       profile: { $0.extendedGamepad })
        guard changes != nil || launch else { return }
        publishControllers(roster.entries, launch: launch)
    }

    @MainActor private func publishControllers(_ current: [Roster.Attachment], launch: Bool = false) {
        let live = current.compactMap { entry -> (GCController, GCExtendedGamepad)? in
            guard let profile = entry.profile else { return nil }
            entry.device.handlerQueue = queue
            return (entry.device, profile)
        }
        let devices = current.map { $0.device }
        BCDControllerHub.shared.deckReconcile(devices)
        PadStickMouse.shared.deckRefresh(devices)
''')
    section(pad, '            for i in controllers.indices {\n                guard let old = controllers[i],',
            '                profiles[i]?.valueChangedHandler = nil',
            '''            // A saved player's profile may have arrived after another
            // device took that slot in the library. Resolve conflicts once,
            // before launch. Never evict someone during a game.
            let saved = BCDPlayersLive.settings().assigned
            let claims = launch ? saved.filter { playerKeys.values.contains($0.value) } : [:]
            for i in controllers.indices {
                guard let old = controllers[i] else { continue }
                if let key = playerKeys[ObjectIdentifier(old)],
                   claims[i] == nil || claims[i] == key,
                   !claims.contains(where: { $0.key != i && $0.value == key }) { continue }
''')
    replace(pad, '                profiles[i]?.valueChangedHandler = nil',
            '''                if i == 0 {
                    LibraryController.shared.deckDisconnected()
                    hidBatteryCountdown = 0
                    if keyboardMouse != nil { PadKeyboardMouse.shared.releaseAll("controller disconnected") }
                }
                profiles[i]?.valueChangedHandler = nil''')
    replace(pad, '            for (controller, profile) in live {',
            '''            // If several pads arrive together, an unassigned one
            // must not take a saved player's free slot first. Compute keys
            // in discovery order above, keep existing players in place.
            func hasFreeChoice(_ device: GCController) -> Bool {
                guard let key = playerKeys[ObjectIdentifier(device)] else { return false }
                return saved.contains { slot, preferred in
                    preferred == key && controllers.indices.contains(slot) && controllers[slot] == nil
                }
            }
            let ordered = saved.isEmpty ? live : live.sorted { hasFreeChoice($0.0) && !hasFreeChoice($1.0) }
            for (controller, profile) in ordered {''')
    # Reset the edge detector even if the same button is the first input after reconnect.
    replace('Library', "    /// One sample of player 1's pad, in XInput button bits and stick units.",
            '''    func deckDisconnected() {
        lock.lock()
        last = 0; heldNavigation = 0; nextNavigationRepeat = 0
        homeSince = nil; homeSent = false; chord.reset()
        let wasConnected = announced
        announced = false
        lock.unlock()
        if wasConnected { DispatchQueue.main.async { self.connected = false } }
    }

    /// One sample of player 1's pad, in XInput button bits and stick units.''')
    hub = 'BCDControllerHub'
    replace(hub, '        let now = GCController.controllers()\n        for entry in attached',
            '''        deckReconcile(GCController.controllers())
    }

    func deckReconcile(_ now: [GCController]) {
        guard started, isOn, samplePads == nil else { return }
        for entry in attached''')
    replace(hub, '        guard isOn, samplePads == nil, !attached.contains(where: { $0.controller === controller }) else { return }',
            '''        guard isOn, samplePads == nil else { return }
        if let previous = attached.first(where: { $0.controller === controller }) {
            guard previous.profile !== controller.extendedGamepad else { return }
            detach(controller)
        }''')
    replace('HardwareInput', '''    private func refreshControllers() {
        let pads = GCController.controllers().filter { $0.extendedGamepad != nil }''',
            '''    // The mouse also observes controller notifications. Keep its refresh
    // in sync with the input queue even if its observer runs last. Fall back
    // to GameController until the gamepad publisher is active.
    private var deckControllers: [GCController]?
    func deckRefresh(_ devices: [GCController]) {
        deckControllers = devices
        if started { refreshControllers() }
    }

    private func refreshControllers() {
        let pads = (deckControllers ?? GCController.controllers()).filter { $0.extendedGamepad != nil }''')
