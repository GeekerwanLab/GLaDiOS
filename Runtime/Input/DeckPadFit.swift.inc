// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
    // Keep a resize out of bcd-controls.json and out of the per-game
    // comparison with the shared layout. Revert can recover this same pair.
    private var deckFit: (stored: [TouchControl], drawn: [TouchControl])?
    private(set) var deckPadRevision = 0
    private var deckUsesPreset: Bool {
        layoutID == ControlPresetLayout.xboxID || layoutID == ControlPresetLayout.Arrangement.leftHanded.id
    }

    var deckStoredControls: [TouchControl] {
        deckUsesPreset ? deckSavedBaseline(controls) : controls
    }

    func deckSavedBaseline(_ controls: [TouchControl]) -> [TouchControl] {
        guard let deckFit, controls == deckFit.drawn else { return controls }
        return deckFit.stored
    }

    // A working copy can be saved before Done, including if the app exits
    // during an edit. Don't mistake that copy for a stock layout next time.
    var deckStoredLayout: String? {
        editing && deckUsesPreset && controls != editBaseline ? nil : layoutID
    }

    func deckFitController(_ layout: DeckPadLayout) {
        guard ControlPresetsModel.enabled, deckUsesPreset, !editing || controls == editBaseline else { return }
        let buttons = layout.buttons(mirrored: layoutID == ControlPresetLayout.Arrangement.leftHanded.id)
        guard !buttons.isEmpty, controls.count == buttons.count else { return }
        var updated = controls
        for (i, button) in buttons.enumerated() {
            let old = controls[i]
            guard old.action.padName == button.name, old.zone == nil, old.face == nil,
                  old.padBinding == nil, old.locked != true, old.latch != true else { return }
            updated[i].nx = button.x
            updated[i].ny = button.y
            updated[i].scale = button.diameter / ControlPresetLayout.baseDiameter
        }
        guard updated != controls else { return }
        deckFit = (deckStoredControls, updated)
        if editing { editBaseline = updated }
        loading = true
        controls = updated
        loading = false
    }
