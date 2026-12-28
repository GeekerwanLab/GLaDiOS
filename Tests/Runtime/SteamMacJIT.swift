// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension SteamMacCheck {
    @MainActor static func testJIT(in root: URL) throws {
        let account = SteamOwnedLibrary.shared
        let directory = root.appendingPathComponent("jit")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        account.folder = directory
        SteamGamesModel.shared.games = []
        for profile in DeckMacJIT.allCases {
            let build = profile.build
            let id = build.appID
            let wasWindows = DeckMacInstall.windowsRequested(id)
            DeckMacInstall.preferWindows(nil, for: id)
            defer { DeckMacInstall.preferWindows(wasWindows, for: id) }
            var info = product(id: id)
            info.buildID = build.buildID
            info.launches[1].executable = build.bundle
            var depots = profile.additionalDepots
            depots[build.depotID] = build.manifestID
            info.depots = depots.map { .init(depotID: $0.key, oslist: "macos", manifests: ["public": $0.value]) }
            info.depots.append(.init(depotID: 43, oslist: "windows", manifests: ["public": 1]))
            precondition(DeckMacPorts.supported(info).contains(build))
            precondition(info.deckMacBuild([build]) == build)
            let owned = try JSONDecoder().decode(SteamOwnedGame.self, from: JSONEncoder().encode(SteamOwnedGame(info)))
            account.owned = owned
            var details = BCDGameDetails()
            if profile == .baldursGate {
                let saved = try DeckMacStorage.choice(in: directory)
                defer { DeckMacStorage.preferOnDemand(saved) }
                DeckMacStorage.preferOnDemand(false)
                let edition = DeckMacPacks.edition
                let row = DeckMacPorts.versionRow(owned)
                precondition(row?.choices.map(\.value) == ["auto", "macos", edition, "windows"])
                precondition(row?.value == "auto")
                DeckMacPorts.setEdition(edition, appID: Int(id))
                precondition(DeckMacPorts.versionRow(owned)?.value == edition)
                _ = DeckMacPorts.downloadInfo(owned, into: &details)
                precondition(details.installWarning?.contains(deckText("按需", "on-demand")) == true)
                DeckMacPorts.setEdition("macos", appID: Int(id))
                precondition(DeckMacPorts.versionRow(owned)?.value == "macos")
            } else {
                precondition(DeckMacPorts.versionRow(owned)?.choices.contains { $0.value == DeckMacPacks.edition } == false)
            }
            _ = DeckMacPorts.downloadInfo(owned, into: &details)
            precondition(owned.deckPort == build && details.installWarning?.contains("JIT") == true)
            let plan = try DeckMacInstall.choose(info, steamApps: directory)
            precondition(plan?.manifests == depots && plan?.bundles == [build.bundle])
            var changed = info
            changed.buildID += 1
            precondition(changed.deckOffersMac && changed.deckMacBuild([build]) == nil)
            changed = info
            changed.branch = "preview"
            precondition(changed.deckMacBuild([build]) == nil)
            changed = info
            changed.launches[1].executable = "Other.app"
            precondition(changed.deckMacBuild([build]) == nil)
            changed = info
            changed.deckOSExtended = "macos64"
            precondition(changed.deckOffersMac && DeckMacPorts.supported(changed).isEmpty)

            func record(_ items: [UInt32: UInt64], beta: String = "public") throws -> SteamValue {
                try AppManifestWriter.writeManifest(appID: id, name: "Test", installDir: "Test",
                    buildID: build.buildID, steamID: 0, steamAppsPath: directory.path,
                    installedDepots: items.map { .init(depotID: Int($0.key), manifestGID: $0.value) },
                    betaKey: beta, deckMac: true)
                return SteamInstallFiles.record(appID: Int(id), steamApps: directory)!
            }
            func canPlay(_ state: SteamValue) -> Bool {
                DeckMacPorts.matches(state, appID: Int(id), folder: "Test")
            }
            let ok = try record(depots)
            precondition(canPlay(ok) && !profile.verify(in: directory))
            // A different version can try the generic runtime. The exact
            // pinned build must never fall through if its record was damaged.
            precondition(DeckMacTrial.Record(ok, appID: id, folder: "Test") == nil)
            var newer = ok.fields
            newer["buildid"] = .text(String(build.buildID + 1))
            let other = DeckMacTrial.Record(.object(newer), appID: id, folder: "Test")
            precondition(other != nil)
            var latest = info
            latest.buildID += 1
            let generic = try other!.source(latest)
            precondition(generic.entry == .application(build.bundle) && generic.depots == depots)
            do {
                _ = try other!.source(info)
                preconditionFailure("stale public build")
            } catch DeckMacTrial.Failure.changed {}
            for (field, value) in ["stateflags": "6", "buildid": "1", "appid": "1", "installdir": "Other"] {
                var fields = ok.fields
                fields[field] = .text(value)
                precondition(!canPlay(.object(fields)))
            }
            let beta = try record(depots, beta: "other")
            precondition(!canPlay(beta))
            for depot in depots.keys {
                changed = info
                let index = changed.depots.firstIndex { $0.depotID == depot }!
                changed.depots[index].manifests["public"] = 99
                precondition(changed.deckMacBuild([build]) == nil)
                var wrong = depots
                wrong[depot] = 99
                let updated = try record(wrong)
                precondition(!canPlay(updated))
                precondition(DeckMacTrial.Record(updated, appID: id, folder: "Test") == nil)
                wrong.removeValue(forKey: depot)
                let incomplete = try record(wrong)
                precondition(!canPlay(incomplete))
            }
        }
    }
}
