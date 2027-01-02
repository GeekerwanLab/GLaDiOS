#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Compile the real Steam install planner and GLaDiOS preflight without UIKit."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
app = Path(sys.argv[1]) / "app/Madeira"
install = (app / "DockInstallers.swift").read_text()
game = (app / "MadeiraDock.swift").read_text()
entry = (app / "SwiftSteam/Library/SteamAppInfo.swift").read_text()
view = (app / "ContentView.swift").read_text()
order = [view.index(key, view.index("private func startDock(")) for key in (
    "let request = DeckDockRequest()", "DockStartScreen.launchGate.begin(",
    "await SteamOwnedLibrary.shared.launchOptions(", "await DeckPartnerInstaller.needsWeb(",
    "DockStartScreen.launchGate.end()", "DeckPartnerInstaller.shared.prepare(",
    "guard jitReadyForLaunch(", "guard await request.prepareSteam() else { return }",
    "try MadeiraDock.writeHandoff(", "StikJITHelper.exeWindowAutoMB = 0",
    "BCDWinTypesAuto.prepare(folder: installFolder,", "let dockTuned = exportDockLayer()", "DockInstallers.prepare(",
    "runWineFullSequence(profile: profile, keepInstallScript: DockInstallers.script != nil,")]
assert order == sorted(order)
dock = view[view.index("private func startDock("):order[0]]
assert dock.index("DeckDockRequest.canCheckSteam(now: since") < dock.index("guard cloudClear(game.id")
assert "requestedAt: since" in dock and "launchGate.begin(now: since)" in view
direct = view[view.index("private func launchLibraryEntry("):view.index("private func startLibraryEntry(")]
assert direct.index("DeckDockRequest.canCheckSteam(") < direct.index("cloudClear(appID,")
lookup = view[order[1]:order[4]]
for wait in ("await SteamOwnedLibrary.shared.launchOptions(", "await DeckPartnerInstaller.needsWeb("):
    assert lookup[lookup.index(wait):].splitlines()[1].strip() == "guard request.resumeIfCurrent() else { return }"
mac = view[view.index("private func startMac("):view.index("private func launchLibraryEntry(")]
assert mac.index("DeckMacPlayer.check(install)") < mac.index("if DeckMacPlayer.busy { DeckDockRequest.supersede() }")
assert "dockGame: DockInstallers.installsOnly ? nil : game.id" in view
assert "Set(layer.keys).subtracting(AutoTune.userKeys(profile))" in view
assert "let eaBrowser = !layer.isEmpty && DeckPartnerPlan.usesInstalledEABrowser(" in view
assert "app: game.id, ea: DeckPartnerPlan.usesEA(options, app: game.id))" in view
assert "return eaBrowser" in view
assert "dockTuned: dockTuned," in view
assert "dockEA: DeckPartnerPlan.usesEA(options, app: game.id, selected: launchOption)" in view
assert 'if dockLaunch.dock, let dockGame {' in view
assert "dockEA ? BCDLauncherSpec.eaApp.launcherOnlyConfig : []" in view
prepare = view.index("DeckPartnerPlan.prepareSession(app: dockGame, ea: dockEA, launcher: launcher,")
assert "let displayPixels = DeckDisplayPolicy.game(profile?.resolution).map { $0.w * $0.h }" in view[prepare - 120:prepare]
assert "tuned: dockTuned, installing: keepInstallScript, displayPixels: displayPixels," in " ".join(view[prepare:prepare + 320].split())
session = view[prepare:view.index('logStore.log("[game-libraries] applied session settings")', prepare)]
assert "originalAllowsReserve: {" in session and "guard gameConfigReady else { return false }" in session
assert "DeckPartnerPlan.allowEAReturnReserve(entry: profile.gameConfigText," in session
assert "profileURL: GameProfile(windowsPath: profile.windowsPath).url" in session
preview = (root / "App/Integration/DeckTuneSteam.swift").read_text()
assert "DeckPartnerPlan.allowEAReturnReserve(entry: entry.gameConfigText," in preview
assert "profileURL: GameProfile(windowsPath: entry.windowsPath).url" in preview
profile = view.index("profile.applyEnvironment(dockGame: keepInstallScript ? nil : dockGame, temporary: toolFolder != nil)")
stage = view.index("DeckLibraryRequest.current.stage(app: dockLaunch.dock ? dockGame : nil, ea: dockEA)")
assert profile < stage < prepare < view.index("StikJITHelper.allocatePool(poolSize:")
assert 'setenv("MADEIRA_OPTIN_DLLS", libraries, 1)' not in view
bridge = (app / "WineProcessBridge.m").read_text()
assert bridge.count("if (ideck_finalize_game_libraries())") == 1
assert bridge.index("[madeira-env] game") < bridge.index("if (ideck_finalize_game_libraries())") < \
       bridge.index('const char *optList = getenv("MADEIRA_OPTIN_DLLS")') < bridge.index('unsetenv("MADEIRA_OPTIN_DLLS")')
assert 'logStore.log("[game-libraries] using bundled Wine library: " + libraries)' not in view
assert view.count("keepInstallScript: DockInstallers.script != nil") == 1
assert "BCDWineUpgrade.prepareForLaunch(keepInstallScript: keepInstallScript)" in view
font = view.index("try DeckFontBridge.install()")
assert view.index("let upgrade = try BCDWineUpgrade.prepareForLaunch(") < font < profile
fonts = (app.parent / "GLaDiOS/App/Integration/DeckFontBridge.swift").read_text()
assert 'subdirectory: "fonts-ea"' in fonts and 'DeckWineFonts.prepare(' in fonts
assert 'eaFont ?' not in view and 'env.MADEIRA_JAPANESE' not in fonts
session = (app / "BCDSessionLive.swift").read_text()
restart_check = "DockInstallers.canCloseForRestart(drive: MadeiraDock.drive,"
restart = session[session.index("case .restartInstall:"):session.index("case .stopSignIn:")]
assert restart.index("hud.starting?.info.canRestartInstall == true") < \
       restart.index(restart_check + " running: true)") < \
       restart.index("startingInfo().canRestartInstall else { return }") < \
       restart.index("BCDSessionRecorder.closingOnPurpose()") < restart.index("exit(0)")
store = (app / "BCDLiveStore.swift").read_text()
for source, button in ((view, 'Button("Close GLaDiOS") {'), (store, "store.closeForRestart = {")):
    action = source[source.index(button):]
    assert action.index("guard " + restart_check) < \
           action.index("running: wine_process_is_running() != 0 || wineserver_is_running() != 0) else { return }") < \
           action.index("BCDSessionRecorder.closingOnPurpose()") < action.index("exit(0)")
assert "let watchEA = !keepInstallScript && DeckPartnerPlan.usesInstalledEABrowser(app: dockGame ?? 0, ea: dockEA)" in view
assert view.index("deckEALogin = watchEA ? DeckEALoginWindow(") < prepare
assert "deckEALogin = nil" in (app / "Library.swift").read_text()
assert "deckHotPursuit = watchEA && dockGame == DeckPartnerPlan.hotPursuit" in view
library = (app / "Library.swift").read_text()
assert "deckHotPursuit = false" in library
watch = library.split("private func watchDockGameEnd()", 1)[1].split("switch verdict", 1)[0]
assert "hotPursuitEnd(table, enabled: deckHotPursuit, rendered: rendered, closing: asked)" in watch
assert 'report.fields["launch-game-ended"] == "1" && report.fields["shutdown-complete"] == "1"' in watch
verdict = "DeckWitcherExit.verdict(endTable, steamID: activeEntry?.steamAppID,"
assert watch.count(verdict) == 1
assert watch.index("var finalDockReport:") < watch.index("let endTable =") < watch.index(verdict)
assert "places: .standard, grace: grace," in watch.split(verdict, 1)[1]
assert watch.index(verdict) < watch.index("finalDockReport = report")
assert "closeRenderedCleanExit || (deckHotPursuit && drewFrames && !asked &&" in watch
assert 'endTable != table && MadeiraConfig.flag("MADEIRA_DOCK_END_AFTER_CLEAN_EXIT", fallback: true)' in watch
assert session.count(".missedCallback()") == 1
assert session.index("final class BCDLibraryMenuSource") < session.index(".missedCallback()")
assert 'id: "ea.login.notice"' in session and "请勿连续请求验证码" in session
path = view.index("try DeckEAInstallPath.prepare(game,")
assert view.index("DockInstallers.prepare(game,") < path < view.index("runWineFullSequence(profile: profile, keepInstallScript:")
assert "if !DockInstallers.installsOnly, DockInstallers.script == nil," in view[path-360:path]
assert "DeckPartnerPlan.usesEA(options, app: game.id, selected: launchOption)" in view[path-360:path]
assert "note = nil; resetInstallProgress(); logged = []" in install
assert "if let update = pendingUpdate(results, drive: systemDrive(drive), now: now)" in install
assert 'finishedAt = Date()' not in install
assert 'if waitingForEA {' in install
order = [install.index(key, install.index("static func prepare(_ game: DockGame")) for key in (
    "applyRequest(game,", "DeckInstallRecords(found,", "done: records.marked", "records.value(run)")]
assert order == sorted(order)
live = (app / "BCDLiveFrontEnd.swift").read_text()
presenter = live[live.index("private func presentingSheets<"):]
assert ".modifier(DeckPartnerPrompt(focus: focus))" in presenter[:presenter.index("\n    }")]

def part(source, start, stop):
    begin = source.index(start)
    return source[begin:source.index(stop, begin)]

with tempfile.TemporaryDirectory(prefix="ideck-partners-") as temp:
    types = Path(temp) / "Planner.swift"
    types.write_text("""
import Foundation
enum ExternalDrives { static let openedRoots: [(name: String, path: String)] = [] }
enum BCDFormat { static func compactStamp(_ date: Date) -> String { fatalError("Unexpected reset") } }
struct LogStore {
    static let shared = Self()
    func log(_ message: String) { print(message) }
}
""" + part((app / "DockGameEnd.swift").read_text(), "struct DockProcess:", "struct DockHostState:")
        + "enum SteamLaunchScene {\n" + part((app / "DockStartScreen.swift").read_text(), "    static func path(_ image:", "    static func owner(") + "}\n"
        + part(entry, "struct SteamLaunchOption:", "    /// Entries in Steam's order") + "}\n"
        + part(game, "struct DockGame:", "\n}") + "\n}\n"
        + part(install, "struct SteamInstallRun:", "@MainActor\nenum DockInstallers")
        + part(install, "struct SteamInstallRegistryValue:", "/// madeira-bcd (round 591): `env.MADEIRA_DOCK_SCRIPT_REGISTRY")
        + """
@MainActor enum DockInstallers {
    nonisolated static func flag(_ name: String) -> Bool { true }
    nonisolated static let enabled = true
    static var installsOnly = false
    static var finishedAt: Date?
    static var allSucceeded = false
    static var runsEAAppInstaller = false
    static var sessionPrograms: [SteamInstallProcess] = []
""" + part(install, "    nonisolated static var closingWords", "    /// madeira-bcd: the game's lines a session")
        + part(install, "    nonisolated private static func systemDrive(", "    nonisolated static var builtinRoot:")
        + part(install, "    nonisolated static func found(", "    nonisolated static func machine(") + "}\n")
    out = Path(temp) / "partners"
    core = Path(__file__).resolve().parents[2] / "Core"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", root/"Core/DeckLanguage.swift", types,
                    core / "DeckMacGame.swift", core / "DeckMacBundle.swift",
                    app / "WineRuntime/BCDWineUpgrade.swift", app / "MadeiraConfig.swift", app / "SteamKeyValues.swift",
                    root / "App/Integration/DeckPartnerPlan.swift",
                    app / "DockReset.swift", app / "BCDGameSetupRules.swift", app / "BCDGameSetup/BCDRegistryEdit.swift",
                    root / "App/Integration/DeckEAInstallProgress.swift",
                    root / "App/Integration/DeckEAInstallPath.swift",
                    root / "App/Integration/DeckEALoginWindow.swift",
                    root / "Tests/Runtime/PartnerLaunch.swift", "-o", out], check=True)
    for language in ("en", "zh-Hans"):
        subprocess.run([out, "-GLaDiOS.interfaceLanguage", language], check=True)

    # Parse synthetic host reports with the real Dock parser and failure text.
    # The live, three-minute wait for another device is a separate Steam
    # response. Exercise the localized status as well as the final report.
    model = (app / "MadeiraDockModel.swift").read_text()
    report = Path(temp) / "DockReport.swift"
    report.write_text("""
import Foundation
enum MemoryRights { static let lacking = false }
enum MadeiraDock {
""" + part(game, "    struct Report {", "    @MainActor private static var lastReport =") + """
    static func sessionWait(_ report: Report) -> String? {
        var status: String?
""" + part(model, '                if report.fields["launch-session-wait"]', "                // The session starts") + """
        return status
    }
}
""")
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", root/"Core/DeckLanguage.swift", report,
                    root / "App/Integration/DeckDockExit.swift",
                    root / "Tests/Runtime/DockLicence.swift", "-o", out], check=True)
    for language in ("en", "zh-Hans"):
        subprocess.run([out, "-GLaDiOS.interfaceLanguage", language], check=True)

    # Use the restored gates and session reconciliation with controlled waiters.
    owned = (app / "SteamOwnedLibrary.swift").read_text()
    gates = Path(temp) / "Gates.swift"
    screen = (app / "DockStartScreen.swift").read_text()
    changed = part(owned, "    private func signInChanged()", "        cloudAccessRevision")
    assert changed.index("guard now != signedIn") < changed.index("resumeAfterSession.removeAll()")
    ended = part(owned, "outcome: outcome, queueEmpty: queue.isEmpty)", "        pump()").split("\n", 1)[1]
    gates.write_text("import Foundation\n" + part(screen, "struct DockLaunchGate {", "\n}") + "\n}\n"
                     + part(owned, "@MainActor final class SteamConnectionGate {", "\n}") + "\n}\n"
                     + "extension SteamOwnedLibrary {\n"
                     + part(owned, "    func sessionChanged(active running:", "    /// Before Madeira Dock writes")
                     + part(owned, "    func pauseForBackground() {", "    // MARK: Downloads")
                     + part(owned, "    func pause(_ appID: Int) {", "\n    }") + "\n    }\n"
                     + "    func downloadEnded() {\n        active = nil\n" + ended + "    }\n"
                     + part(owned, "    func dockEnded() {", "\n    }") + "\n    }\n"
                     + part(owned, "    private var sessionRunning: Bool", "    private func startTimer()") + "}\n")
    subprocess.run(["xcrun", "swiftc", "-O", "-j", "1", "-num-threads", "1", "-parse-as-library", gates,
                    root / "App/Integration/DeckDockRequest.swift",
                    root / "Tests/Runtime/DockRequests.swift", "-o", out], check=True)
    subprocess.run([out], check=True)

    # Exercise the same cloud dialog and errors a launcher displays before
    # handing off to Steam. Keep the hold states and actions distinct.
    library = (app / "Library.swift").read_text()
    alert = (app / "AutoTuneViews.swift").read_text()
    assert "copy.title = BCDLiveSessionArt.displayTitle(entry)" in alert
    assert "content.alert(words?.headline" in alert and "presenting: offers.offer" in alert
    assert "AutoTuneAsk.message(display) : display.message" in alert
    assert "LogUpload.send(log, game: offer.title" in alert
    # The library stays mounted behind a Mac guest. Its controller must
    # not drive the hidden library, or steal the closing cloud prompt.
    command = part(live, "    private func command(_ name: String) {", "        switch name {")
    assert (command.index("if systemMenu.closingCloud") < command.index("if DeckMacPlayer.routeCommand(name)")
            < command.index("if let sheet = live.sheet"))
    # A second identical Duo prompt must register fresh controller actions.
    menu = (app / "BCDMenu.swift").read_text()
    assert "cardID: notice.id" in live
    assert "var cardID: UUID? = nil" in menu
    assert "BCDMenuCard(content: content, prefix: prefix) { model.pick($0) }.id(content.cardID)" in menu
    exit_text = part(library[library.index("    private func exitReport()"):],
                     "        let kind: String\n        switch status {", "\n    }")
    notices = Path(temp) / "CloudNotice.swift"
    notices.write_text("""
import Foundation
import Combine
struct BCDGame {}
struct BCDGameQuestion {}
final class BCDStore {}
""" + part(menu, "struct BCDMenuItem: Identifiable", "    // MARK: A game") + """}
enum DockGameEndRules { static let abortStatus: UInt32 = 3 }
func exitDetail(_ status: UInt32) -> String {
""" + exit_text + """
}
enum DockOffline {
    static var networkDown = false
    static var accountSaved: Bool?
}
extension SteamOwnedLibrary {
""" + part(owned, "    enum CloudHold:", "    static var cloudPlayCheck:") + """
}
@MainActor final class LibraryModel {
    let entries = [(id: 11, steamAppID: 1), (id: 22, steamAppID: 2)]
    var showDetail: Int?
""" + part(library, "    struct CloudNotice:", "    /// The entry whose details page")
        .replace("@Published ", "") + """
}
@MainActor struct NoticeView {
    let library = LibraryModel()
    let systemMenu = BCDMenuModel()
""" + part(live, "    private func command(_ name: String) {", "        guard (library.current == nil")
        .replace("private func command", "func command") + """
        preconditionFailure("A command escaped to page or prompt routing before closed()")
    }
""" + part(view, "    private func cloudClear(", "    /// A Home Screen shortcut waiting")
        .replace("private func cloud", "func cloud") + "}\n")
    subprocess.run(["xcrun", "swiftc", "-O", "-j", "1", "-num-threads", "1", "-parse-as-library", root/"Core/DeckLanguage.swift", notices,
                    app / "SwiftSteam/Core/SteamError.swift",
                    root / "Tests/Runtime/CloudNotices.swift", "-o", out], check=True)
    for language in ("en", "zh-Hans"):
        subprocess.run([out, "-GLaDiOS.interfaceLanguage", language], check=True)
