# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Wire the native practice sheet into the normal, authenticated Steam Play flow."""


def integrate(replace):
    def edit(old, new):
        replace("ContentView", old, new)

    prompt = "            .modifier(DeckPartnerPrompt(focus: focus))"
    replace("BCDLiveFrontEnd", prompt, prompt + "\n            .modifier(DeckCorsaPrompt())")
    signature = "profile originalProfile: LibraryEntry? = nil, requestedAt: Double? = nil"
    edit(signature, signature + ", corsa: DeckCorsaLaunch.Decision? = nil")
    guard = "!DeckJITNetwork.shared.busy, !DeckPartnerInstaller.shared.busy"
    edit(guard, guard + ", !DeckCorsaLaunch.shared.busy")
    for retry in ("startDock(game, compactPool: compactPool, profile: originalProfile, requestedAt: since",
                  "startDock(game, compactPool: compactPool, profile: originalProfile",
                  "startDock(game, compactPool:compactPool, profile:originalProfile"):
        edit(retry + ")", retry + ", corsa: corsa)")

    ready = '            DeckJITNetwork.record("steam.preflight.done")'
    edit(ready, '''            if corsa == nil, game.id == DeckCorsa.app {
                do {
                    if try DeckCorsaLaunch.shared.offer(game, entry:originalProfile, options:options, play:{ decision in
                        guard request.resumeIfCurrent() else { return }
                        startDock(game, compactPool:compactPool, profile:originalProfile, corsa:decision)
                    }) { return }
                } catch { library.error = error.localizedDescription; return }
            }
''' + ready)
    edit("dockTitle:dockTitle, request:request)", "dockTitle:dockTitle, request:request, corsa:corsa)")
    edit("dockTitle:String, request:DeckDockRequest)",
         "dockTitle:String, request:DeckDockRequest, corsa:DeckCorsaLaunch.Decision?)")
    selected = "            let selected = options?.first { $0.index == dockLaunch.index }"
    edit(selected + "\n            if let originalProfile {", selected + '''
            if case .drive = corsa {
                let base = originalProfile ?? library.steamEntry(game)
                profile = try DeckCorsaLaunch.profile(BCDLocalFXLive.session(base.matchingPanel(), option:selected),
                                                      game:game, option:selected)
            } else if let originalProfile {''')
    # Stage before taking the Steam hold. An obsolete request must never release
    # a subsequent launch's connection or persist its choice.
    steam = "            guard await request.prepareSteam() else { return }"
    edit(steam, '''            if case .drive = corsa {
                do {
                    let display = DeckDisplayPolicy.game(profile?.resolution)
                        ?? DeckDisplayPolicy.desktop(MadeiraConfig.get("desktop-size"),
                            automatic: DeckDisplayPolicy.recommended(ResolutionChoices.screen.pixels))
                    guard try await DeckCorsaLaunch.prepare(corsa, game:game, display:display, request:request)
                        else { return }
                } catch {
                    if request.resumeIfCurrent() { fail(error) }
                    return
                }
            }
''' + steam)
