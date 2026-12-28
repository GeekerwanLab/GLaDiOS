// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

@MainActor final class DeckLinkModel: ObservableObject {
    enum State { case idle, running, checking, pausing, paused, failed, ready }
    @Published var address = ""
    @Published var state: State = .idle
    @Published var received: Int64 = 0
    @Published var total: Int64 = -1
    @Published var message: String?
    @Published var filename = ""
    @Published var result: DeckDownloadedFile?
    private var checkpoint: Data?
    private var checkpointURL: URL?
    private var transfer: DeckPatchDownload?
    private var id = UUID()

    var busy: Bool { [.running,.checking,.pausing].contains(state) }
    var canResume: Bool { checkpoint != nil && checkpointURL == (try? DeckPatchURL.parse(address)) }
    var hasWork: Bool { state != .idle }

    func start(continueDownload: Bool) {
        guard !busy else { return }
        do {
            let url = try DeckPatchURL.parse(address)
            let token = UUID()
            id = token
            let task = try DeckPatchDownload(url: url) { [weak self] event in
                Task { @MainActor in
                    guard let self, self.id == token else { return }
                    self.apply(event)
                }
            }
            transfer = task
            state = .running
            message = nil
            result = nil
            received = 0
            total = -1
            let resume = continueDownload && canResume ? checkpoint : nil
            checkpoint = nil
            checkpointURL = url
            task.start(resume: resume)
        } catch { message = DeckFileError.text(error); state = .failed }
    }

    private func apply(_ event: DeckPatchDownload.Event) {
        switch event {
        case .progress(let bytes, let expected):
            received = bytes
            total = expected
        case .hashing:
            state = .checking
        case .ready(let file):
            result = file
            filename = file.name
            state = .ready
            transfer = nil
            address = ""
        case .paused(let data):
            checkpoint = data
            state = .paused
            if data == nil { message = deckText("服务器未提供断点，继续时需要重新下载。", "The server didn’t provide a resume point. Resuming will restart the download.") }
            transfer = nil
        case .failed(let reason, let data):
            message = reason
            checkpoint = data
            state = .failed
            transfer = nil
        }
    }

    func pause() {
        guard state == .running else { return }
        state = .pausing
        transfer?.pause()
    }

    func reset() {
        id = UUID()
        transfer?.cancel()
        transfer = nil
        checkpoint = nil
        checkpointURL = nil
        result = nil
        state = .idle
        message = nil
        address = ""
        filename = ""
    }
}

struct DeckDownloadPanel: View {
    @ObservedObject var download: DeckLinkModel
    @ObservedObject var files: DeckFileModel
    @Environment(\.dismiss) private var dismiss
    @State private var insecure = false
    @State private var resumeRequest = false
    @State private var copied = false
    @State private var discard = false
    @FocusState private var editingAddress: Bool

    var body: some View {
        NavigationStack {
            Form {
                if let file = download.result {
                    Section {
                        TextField(String(), text: $download.filename, axis: .vertical)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .deckFileLabel(deckText("保存名称", "Save As"))
                        if (try? DeckFilePath.component(download.filename)) == nil {
                            Text(DeckFileError.path.localizedDescription).foregroundStyle(DeckInk.danger)
                        }
                        LabeledContent(deckText("文件大小", "File Size"), value: DeckFileModel.size(file.size))
                        Text("SHA-256").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: file.sha256).font(.footnote.monospaced()).textSelection(.enabled)
                        Button(copied ? deckText("已复制", "Copied") : deckText("复制 SHA-256", "Copy SHA-256")) { UIPasteboard.general.string = file.sha256; copied = true }
                    } header: { Text(deckText("下载完成，请核对来源和校验值", "Download complete. Check the source and checksum.")) }
                    Section {
                        Text(verbatim: files.windows).font(.footnote.monospaced())
                        Button(deckText("保存到此处", "Save Here")) {
                            let name = download.filename
                            dismiss()
                            files.stage(.saveDownload, onSuccess: { download.reset() }) { batch, path in
                                try file.stage(batch, into: path, as: name)
                            }
                        }.disabled(!files.writable || (try? DeckFilePath.component(download.filename)) == nil)
                        Button(deckText("返回选择其他文件夹", "Choose Another Folder")) { dismiss() }
                    } footer: { Text(deckText("请先保存，再从列表中选择解压或运行。", "Save the file first, then select it in the list to extract or run it.")) }
                } else {
                    Section {
                        // Disabling a focused multiline UITextView while a
                        // Form changes rows can loop in resignFirstResponder.
                        // Keep the long URL editable as a single text field,
                        // and show only the source host during the transfer.
                        if !download.busy {
                            TextField(deckTitle: deckText("粘贴下载直链", "Paste a direct download link"), text: $download.address)
                                .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                                .focused($editingAddress).submitLabel(.go)
                                .onSubmit { if !download.address.isEmpty { begin(false) } }
                                .accessibilityIdentifier("files.download.link")
                                .privacySensitive()
                        }
                        if let host = (try? DeckPatchURL.parse(download.address))?.host {
                            LabeledContent(deckText("来源", "Source"), value: host)
                        }
                        if download.busy {
                            status
                        } else {
                            if let message = download.message { Text(message).foregroundStyle(DeckInk.warning) }
                            if download.canResume { Button(deckText("继续下载", "Resume")) { begin(true) } }
                            Button(download.state == .idle ? deckText("下载", "Download") : deckText("重新下载", "Download Again")) { begin(false) }
                                .accessibilityIdentifier("files.download.start")
                                .disabled(download.address.isEmpty)
                        }
                    } header: { Text(deckText("下载补丁或其他文件", "Download a patch or file")) } footer: {
                        Text(deckText("支持 GitHub 发布页的附件直链。优先使用 HTTPS。需要登录的网站请用 Safari 下载，再从「文件」导入。下载和断点只在本次文件管理期间保留。",
                                "Direct links to GitHub release assets are supported. Use HTTPS when possible. For sites that require sign-in, download with Safari and import from Files. Downloads and resume data last only until you leave the file manager."))
                    }
                }
                if download.hasWork {
                    Button(download.busy ? deckText("取消下载", "Cancel Download") : deckText("丢弃本次下载", "Discard Download"), role: .destructive) { discard = true }
                }
            }
            .deckToolList()
            .navigationTitle(deckText("下载文件", "Download File")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(deckText("返回", "Back")) { dismiss() } } }
            .alert(deckText("使用未加密的 HTTP？", "Use unencrypted HTTP?"), isPresented: $insecure) {
                Button(deckText(deckText("取消", "Cancel"), "Cancel"), role: .cancel) {}
                Button(deckText("尝试下载", "Try Downloading")) { download.start(continueDownload: resumeRequest) }
            } message: { Text(deckText("请优先向发布者获取 HTTPS 链接。HTTP 文件可能被替换，系统也可能阻止下载。", "Ask the publisher for an HTTPS link first. Files sent over HTTP could be replaced in transit, and the system may block the download.")) }
            .alert(deckText("丢弃本次下载？", "Discard this download?"), isPresented: $discard) {
                Button(deckText(deckText("取消", "Cancel"), "Cancel"), role: .cancel) {}
                Button(deckText("丢弃", "Discard"), role: .destructive) {
                    copied = false
                    download.reset()
                }
            } message: { Text(deckText("已下载的临时文件和断点将被清除。", "The temporary download and resume data will be deleted.")) }
        }
    }

    @ViewBuilder private var status: some View {
        if download.state == .checking { ProgressView(deckText("正在计算 SHA-256", "Calculating SHA-256…")) }
        else if download.state == .pausing { ProgressView(deckText("正在保存断点", "Saving resume data…")) }
        else {
            if download.total > 0 {
                ProgressView(value: min(1, Double(download.received)/Double(download.total)))
                Text("\(DeckFileModel.size(download.received)) / \(DeckFileModel.size(download.total))")
                    .monospacedDigit()
            } else { ProgressView(deckText("已接收 \(DeckFileModel.size(download.received))", "Received \(DeckFileModel.size(download.received))")) }
            Button(deckText("暂停", "Pause")) { download.pause() }
        }
    }

    private func begin(_ resume: Bool) {
        editingAddress = false
        if (try? DeckPatchURL.parse(download.address))?.scheme?.lowercased() == "http" {
            resumeRequest = resume
            insecure = true
        } else { download.start(continueDownload: resume) }
    }
}
