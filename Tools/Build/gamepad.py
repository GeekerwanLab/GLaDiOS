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
    # Respect explicit per-game opt-out and leave games using keys untouched.
    replace(live, '            settings.append(Self.toggle("padauto",',
            '''            if entry.controllerMode != "keys" && GamepadInput.enabled {
                let reserve = profile.get("env.MADEIRA_PAD_EARLY_SLOT").map { $0 == "1" }
                    ?? GamepadInput.optIn("MADEIRA_PAD_EARLY_SLOT")
                settings.append(Self.toggle("deckEarlyPad", "启动时预留玩家 1 手柄", reserve,
                    note: "仅在中途接入无效时开启。即使没接手柄，游戏也会看到一个空闲手柄，可能切换按键提示。下次启动生效。"))
            }
            settings.append(Self.toggle("padauto",''')
    replace(live, '        case "padauto":',
            '''        case "deckEarlyPad":
            setLine(game, "env.MADEIRA_PAD_EARLY_SLOT", on ? "1" : (GamepadInput.optIn("MADEIRA_PAD_EARLY_SLOT") ? "0" : ""))
        case "padauto":''')
    section(pad, '    /// Publish player 1 before the game looks', '    /// ml2100: how player 1 reaches Windows,',
            '''    /// Some games cache the first controller scan and ignore device-change
    /// notifications. Explicit opt-in only, including when no input is attached yet.
    @MainActor func reserveSessionSlot(touchControls: Bool) {
        let reserve = MadeiraConfig.gameValue("env.MADEIRA_PAD_EARLY_SLOT").map { $0 == "1" }
            ?? Self.optIn("MADEIRA_PAD_EARLY_SLOT")
        guard Self.enabled, reserve, LibraryModel.shared.controllerMode != "keys" else { return }
        queue.async { [self] in touchState.reserved = true; sample() }
        LogStore.shared.log("[xinput] slot=0 reserved for this session")
    }

''')
    # Route notifications through the same queue as ordinary button samples.
    replace(pad, '    @MainActor private var profileTimer: Timer?',
            '''    @MainActor private var profileTimer: Timer?
    @MainActor private var roster = DeckPadRoster<GCController, GCExtendedGamepad>()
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
            '''    @MainActor private func controllersChanged(joining: GCController? = nil, leaving: GCController? = nil) {
        settling?.cancel()
        refreshControllers(joining: joining, leaving: leaving)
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
            '''    @MainActor private func refreshControllers(joining: GCController? = nil, leaving: GCController? = nil) {
        guard let current = roster.reconcile(GCController.controllers(), joining: joining, leaving: leaving,
                                              profile: { $0.extendedGamepad }) else { return }
        let live = current.compactMap { entry -> (GCController, GCExtendedGamepad)? in
            guard let profile = entry.profile else { return nil }
            entry.device.handlerQueue = queue
            return (entry.device, profile)
        }
        let devices = current.map { $0.device }
        BCDControllerHub.shared.deckReconcile(devices)
        PadStickMouse.shared.deckRefresh(devices)
''')
    replace(pad, '                profiles[i]?.valueChangedHandler = nil',
            '''                if i == 0 {
                    LibraryController.shared.deckDisconnected()
                    if keyboardMouse != nil { PadKeyboardMouse.shared.releaseAll("controller disconnected") }
                }
                profiles[i]?.valueChangedHandler = nil''')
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
