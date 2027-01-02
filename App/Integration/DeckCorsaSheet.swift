// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import SwiftUI

struct DeckCorsaSheet: View {
    let item: DeckCorsaLaunch.Request
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: DeckCorsa.Catalog?
    @State private var choice = DeckCorsa.Choice()
    @State private var backup: DeckFilePlan?
    @State private var confirmUndo = false
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                if let catalog {
                    options(catalog)
                } else if problem == nil {
                    ProgressView(deckText("正在读取已安装内容…", "Reading installed content…"))
                }
                if let problem { Text(problem).foregroundStyle(DeckInk.warning) }
                Section {
                    if backup != nil {
                        Button(deckText("撤销上次配置", "Undo last setup")) { confirmUndo = true }
                    }
                    Button(deckText("使用原版启动器", "Use original launcher")) {
                        DeckCorsaLaunch.shared.choose(item, .original)
                    }
                } footer: {
                    Text(deckText("快速驾驶支持单人练习。修改前会备份配置，保留现有操控设置。原版启动器可能无法在此设备上运行。",
                                  "Quick Drive supports solo practice. Settings are backed up before changes. Your controls are preserved. The original launcher may not work on this device."))
                }
            }
            .scrollContentBackground(.hidden)
            .background(DeckInk.backdrop)
            .navigationTitle(deckText("快速驾驶", "Quick Drive"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(deckText("取消", "Cancel")) { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if catalog != nil {
                    Button {
                        DeckCorsaLaunch.shared.choose(item, .drive(choice, item.files))
                    } label: {
                        Label(deckText("开始练习", "Start practice"), systemImage: "flag.checkered")
                            .font(.headline).foregroundStyle(DeckInk.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(DeckInk.action, in: Capsule())
                    }
                    .padding(.horizontal, 22).padding(.vertical, 10)
                }
            }
            .disabled(working)
            .confirmationDialog(deckText("恢复上次修改前的配置？", "Restore settings before the last change?"),
                                isPresented: $confirmUndo, titleVisibility: .visible) {
                if let backup {
                    Button(deckText("恢复配置", "Restore settings"), role: .destructive) {
                        Task { await load(restoring: backup) }
                    }
                }
            }
        }
        .interactiveDismissDisabled(working)
        .tint(DeckInk.active)
        .preferredColorScheme(.dark)
        .task { if catalog == nil { await load() } }
    }

    @ViewBuilder private func options(_ catalog: DeckCorsa.Catalog) -> some View {
        Section(deckText("神力科莎", "Assetto Corsa")) {
            Picker(deckText("车辆", "Car"), selection: $choice.car) {
                ForEach(catalog.cars) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.navigationLink)
            .onChange(of: choice.car) { _, car in
                if let skins = catalog.cars.first(where: { $0.id == car })?.skins,
                   !skins.contains(choice.skin), let first = skins.first { choice.skin = first }
            }
            if let car = catalog.cars.first(where: { $0.id == choice.car }) {
                Picker(deckText("涂装", "Livery"), selection: $choice.skin) {
                    ForEach(car.skins, id: \.self) { Text(Self.label($0)).tag($0) }
                }
            }
            Picker(deckText("赛道", "Circuit"), selection: $choice.track) {
                ForEach(catalog.tracks) { Text($0.name).tag($0.id) }
            }.pickerStyle(.navigationLink)
            Picker(deckText("天气", "Weather"), selection: $choice.weather) {
                ForEach(catalog.weather, id: \.self) { Text(Self.weather($0)).tag($0) }
            }
        }
        Section {
            Picker(deckText("画质", "Graphics"), selection: $choice.graphics) {
                ForEach(DeckCorsa.Graphics.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        } footer: {
            Text(deckText("进入维修区后，点左上方的方向盘图标上赛道。", "In the pits, select the steering wheel at the top left to drive."))
        }
    }

    private static func label(_ name: String) -> String {
        let parts = name.split(separator: "_", maxSplits: 1)
        let value = parts.count == 2 && Int(parts[0]) != nil ? String(parts[1]) : name
        return value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private static func weather(_ id: String) -> String {
        switch id {
        case "1_heavy_fog": deckText("浓雾", "Heavy fog")
        case "2_light_fog": deckText("薄雾", "Light fog")
        case "3_clear": deckText("晴朗", "Clear")
        case "4_mid_clear": deckText("少云", "Mostly clear")
        case "5_light_clouds": deckText("疏云", "Light clouds")
        case "6_mid_clouds": deckText("多云", "Partly cloudy")
        case "7_heavy_clouds": deckText("阴天", "Overcast")
        default: label(id)
        }
    }

    @MainActor private func load(restoring plan: DeckFilePlan? = nil) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let files = item.files
            if let plan {
                guard LibraryModel.shared.current == nil, wine_process_is_running() == 0,
                      wineserver_is_running() == 0 else { throw DeckFileError.busy }
                try plan.undo()
                UserDefaults.standard.removeObject(forKey: DeckCorsaLaunch.defaultsKey)
            }
            let (content, last) = try await Task.detached(priority: .userInitiated) {
                try (files.catalog(), files.latest())
            }.value
            try Task.checkCancellation()
            let saved = UserDefaults.standard.data(forKey: DeckCorsaLaunch.defaultsKey)
                .flatMap { try? JSONDecoder().decode(DeckCorsa.Choice.self, from: $0) }
            backup = last
            choice = try content.resolve(saved)
            catalog = content
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}
#endif
