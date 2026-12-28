// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Deliberately separate selection, preparation and confirmation. Neither an
/// imported URL nor an extracted filename is a launch instruction.
struct DeckToolPanel: View {
    @ObservedObject var files: DeckFileModel
    let item: DeckFileItem
    let submit: (DeckToolRun) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var directory = DeckToolRun.Directory.program
    @State private var graphics = DeckToolRun.Graphics.inherit
    @State private var arguments = ""
    @State private var bits: Int?
    @State private var problem: String?
    @State private var request: DeckToolRun?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(item.name, systemImage: "app.badge")
                        .font(.headline).textSelection(.enabled)
                    if let bits {
                        LabeledContent(deckText("程序类型", "Program Type"), value: bits == 32 ? deckText("Windows x86（32 位）", "Windows x86 (32-bit)") : deckText("Windows x64（64 位）", "Windows x64 (64-bit)"))
                    }
                    LabeledContent(deckText("使用环境", "Environment"), value: files.game.title)
                    Text(files.root?.windowsPath(item.path) ?? "").font(.footnote.monospaced())
                        .textSelection(.enabled).foregroundStyle(.secondary)
                }
                Section {
                    Picker(deckText("工作目录", "Working Directory"), selection: $directory) {
                        ForEach(DeckToolRun.Directory.allCases, id: \.self) { option in Text(verbatim: option.title).tag(option) }
                    }
                    Text(files.root?.windowsPath(directory == .program ? item.path.parent : .root) ?? "")
                        .font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    TextField(deckTitle: deckText("命令行参数（可选）", "Command-line arguments (optional)"), text: $arguments, axis: .vertical)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .lineLimit(1...4)
                        .privacySensitive()
                } footer: {
                    Text(deckText("请勿填写密码、登录令牌或密钥。程序和子进程可能自行保存参数。",
                            "Don’t enter passwords, login tokens or keys. The app and its child processes may save these arguments."))
                }
                Section {
                    DisclosureGroup(deckText("图形兼容性", "Graphics Compatibility")) {
                        Picker("OpenGL", selection: $graphics) {
                            ForEach(DeckToolRun.Graphics.allCases, id: \.self) { option in Text(verbatim: option.title).tag(option) }
                        }
                        Text(deckText("自动模式优先沿用游戏设置，再检查所选 EXE。若提示无法创建窗口，可试用桌面 OpenGL。选择只对本次运行生效。",
                                "Automatic uses the game’s settings first, then checks the selected EXE. Try desktop OpenGL if window creation fails. This choice applies only to this run."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    #if !IDECK_PREVIEW
                    if bits == 32, !EntitlementStatus.check().extendedVA && !EntitlementStatus.check().increasedMemory {
                        Label(deckText("此签名的虚拟地址空间有限，32 位程序可能无法启动。可尝试直接解压或应用差分补丁。",
                                "This signature limits virtual address space. 32-bit programs may fail to start. Try extracting files directly or applying a delta patch."), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(DeckInk.warning)
                    }
                    #endif
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(DeckInk.warning)
                    }
                    Button { prepare() } label: {
                        Label(deckText("在当前游戏环境中运行", "Run in This Game’s Environment"), systemImage: "play.fill")
                    }
                    .accessibilityIdentifier("game.files.run").disabled(bits == nil)
                } footer: {
                    Text(deckText("只运行这一次。原有游戏入口和启动参数会保留。安装结束后请完全退出并重新打开 GLaDiOS，再启动游戏。",
                            "Runs once and keeps the original game entry and launch arguments. After setup, close GLaDiOS in the app switcher and reopen it before playing."))
                }
            }
            .deckToolList()
            .navigationTitle(deckText("运行其他 EXE", "Run Another EXE"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(deckText("返回", "Back")) { dismiss() } } }
            .task {
                do {
                    let root = try files.available(), file = item
                    bits = try await Task.detached { try DeckToolRun.check(root, file) }.value
                } catch { problem = DeckFileError.text(error) }
            }
            .alert(deckText("确认运行可信程序？", "Run this trusted program?"), isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
                   presenting: request) { run in
                Button(deckText("取消", "Cancel"), role: .cancel) {}
                Button(deckText("仅运行这一次", "Run Once")) {
                    #if IDECK_PREVIEW
                    problem = deckText("模拟器只预览操作流程，无法运行 Wine。", "The simulator previews the workflow and can’t run Wine.")
                    #else
                    submit(run)
                    #endif
                }
            } message: { run in
                Text(deckText("\(run.program.name) 将在共享的 Windows 环境中运行，可能修改其他游戏、存档和注册表。请核对来源并先备份存档。文件管理器的撤销无法恢复程序自行写入的内容。",
                        "\(run.program.name) will run in the shared Windows environment. It may change other games, saves or the registry. Verify the source and back up your saves first. File manager undo can’t restore changes made by the program."))
            }
        }
    }

    private func prepare() {
        do {
            let root = try files.available()
            request = try DeckToolRun(gameID: files.game.id, root: root, program: item,
                                      directory: directory, arguments: arguments, graphics: graphics)
        } catch { problem = DeckFileError.text(error) }
    }
}
