// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct DeckDeltaSelection: Identifiable {
    let id = UUID()
    let single: DeckFileItem?
}

struct DeckDeltaPanel: View {
    @ObservedObject var files: DeckFileModel
    let selection: DeckDeltaSelection
    let submit: (DeckDeltaPackage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var problem: String?
    @State private var package: DeckDeltaPackage?
    @State private var target: DeckDeltaSelection?
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    ProgressView(deckText("正在检查补丁并匹配原文件", "Checking patches and matching originals…"))
                } else if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(DeckInk.warning)
                } else if let plan = package {
                    Section {
                        Text(verbatim: files.game.title).font(.headline)
                        Text(deckText("只自动匹配 SHA-256 唯一一致的原文件。请核对游戏版本和每个目标。",
                                "Only unique SHA-256 matches are selected automatically. Check the game version and each destination."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(plan.mappings.indices, id: \.self) { i in
                        row(plan.mappings[i], index: i)
                    }
                    if !plan.assets.isEmpty {
                        Section {
                            Toggle(deckText("同时安装附加资源", "Include Additional Resources"), isOn: Binding(get: { package?.includeAssets == true },
                                                              set: { package?.includeAssets = $0 }))
                            DisclosureGroup(deckText("预览 \(plan.assets.count) 个目标文件", "Preview Targets (\(plan.assets.count))")) {
                                ForEach(plan.assets) { asset in
                                    Text(verbatim: asset.destination.string).font(.footnote.monospaced())
                                }
                            }
                        } footer: {
                            Text(deckText("勾选后将按补丁文件夹的相对路径写入游戏根目录。仅对专门解压出的补丁文件夹使用。",
                                    "Files will be installed in the game folder using paths relative to the patch folder. Only use a folder created specifically to extract this patch."))
                        }
                    }
                    if plan.ignored > 0 {
                        Text(deckText("跳过了 \(plan.ignored) 个特殊文件、程序、存档或备份等项目。", "Skipped \(plan.ignored) entries, including special files, executables, saves and backups.")).font(.footnote)
                    }
                    Section {
                        Button { confirm = true } label: {
                            Label(deckText("校验并准备安装", "Verify & Prepare"), systemImage: "checkmark.shield")
                        }.disabled(!plan.ready)
                    } footer: {
                        Text(deckText("完成校验后将列出全部冲突文件，确认覆盖前不会改动原件。若任一补丁报错，整批取消。",
                                "After verification, you’ll see all conflicts. Originals stay unchanged until you confirm. If any patch fails, the entire batch is canceled."))
                    }
                }
            }
            .deckToolList()
            .navigationTitle(selection.single == nil ? deckText("批量应用差分补丁", "Apply Multiple Delta Patches") : deckText("应用差分补丁", "Apply Delta Patch"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(deckText("返回", "Back")) { dismiss() } } }
            .task { await read() }
            .sheet(item: $target) { row in
                if let root = package?.root, let patch = row.single {
                    DeckPatchPicker(root: root) { selected in
                        guard target?.id == row.id else { return }
                        if let selected, let index = package?.mappings.firstIndex(where: { $0.id == patch.id }) {
                            package?.mappings[index].target = selected
                        }
                        target = nil
                    }
                }
            }
            .alert(deckText("使用这些文件作为目标？", "Use these target files?"), isPresented: $confirm) {
                Button(deckText("取消", "Cancel"), role: .cancel) {}
                Button(deckText("继续校验", "Continue Verification")) { if let package { submit(package) } }
            } message: {
                Text(deckText("请仅使用可信补丁。若补丁未提供原件哈希，请核对发布者提供的校验值。",
                        "Only use trusted patches. If a patch omits the original hash, check the publisher’s checksum."))
            }
        }
    }

    private func row(_ mapping: DeckDeltaPackage.Mapping, index: Int) -> some View {
        Section {
            Button { target = DeckDeltaSelection(single: mapping.patch) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: mapping.patch.path.string).font(.subheadline).foregroundStyle(.primary)
                        Label(mapping.target?.path.string ?? deckText("选择游戏原文件", "Select Original Game File"), systemImage: "arrow.turn.down.right")
                            .font(.subheadline)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                }
            }
            if let expected = mapping.header.original {
                DisclosureGroup(deckText("补丁指定的原件 SHA-256", "Original SHA-256 from patch")) {
                    Text(verbatim: expected).font(.caption.monospaced()).textSelection(.enabled)
                }
            } else {
                TextField(deckTitle: deckText("可粘贴原件 SHA-256", "Paste original SHA-256 (optional)"), text: Binding(get: { package?.mappings[index].expected ?? "" },
                                                       set: { package?.mappings[index].expected = $0.trimmingCharacters(in: .whitespacesAndNewlines) }))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Text(deckText("未提供原件校验值时，必须通过补丁的输出校验。", "Without an original checksum, the output must pass the patch’s verification.")).font(.footnote).foregroundStyle(DeckInk.warning)
            }
        }
    }

    private func read() async {
        defer { loading = false }
        do {
            let root = try files.available(), path = files.path, single = selection.single
            let task = Task.detached(priority: .userInitiated) { try DeckDeltaPackage.scan(root, folder: path, single: single) }
            package = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
        } catch { problem = DeckFileError.text(error) }
    }
}

private struct DeckPatchPicker: View {
    let root: DeckFileRoot
    let select: (DeckFileItem?) -> Void
    @State private var filter = DeckFileFilter()
    @State private var problem: String?

    var body: some View {
        @Bindable var current = filter
        let path = current.snapshot.path, query = current.query
        NavigationStack {
            List {
                Text(verbatim: root.windowsPath(path)).font(.footnote.monospaced())
                if !path.isRoot {
                    Button(deckText("上一级", "Up One Level")) {
                        if filter === current { open(path.parent) }
                    }
                }
                if let problem { Text(problem).foregroundStyle(DeckInk.danger) }
                ForEach(current.rows) { item in
                    Button {
                        guard filter === current, current.query == query, current.requestID == nil else { return }
                        if item.folder { open(item.path) }
                        else { select(item) }
                    } label: {
                        Label(item.name, systemImage: item.folder ? "folder" : "doc")
                    }
                }
            }
            .deckToolList()
            .navigationTitle(deckText("选择原文件", "Select Original")).navigationBarTitleDisplayMode(.inline)
            .searchable(text: $current.query, prompt: deckText("筛选当前目录", "Filter this folder"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(deckText("取消", "Cancel")) { select(nil) } } }
            .task(id: current.requestID) { await current.search() }
            .task(id: ObjectIdentifier(current)) {
                let location = root
                do {
                    let task = Task.detached { try DeckFileFilter.Snapshot(originalsIn: location, at: path) }
                    let data = try await withTaskCancellationHandler(operation: { try await task.value },
                                                                    onCancel: { task.cancel() })
                    if !Task.isCancelled, filter === current { current.replace(data) }
                } catch {
                    if !Task.isCancelled, filter === current { problem = DeckFileError.text(error) }
                }
            }
        }
    }

    // Invalidate old rows, bindings and pending reads synchronously, even on a rapid round trip.
    private func open(_ path: DeckFilePath) {
        let next = DeckFileFilter()
        next.replace(.init([], at: path))
        filter = next
        problem = nil
    }
}
