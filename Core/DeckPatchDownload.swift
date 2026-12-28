// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit
import Darwin

/// Standalone download session. No Steam cookie, account, shared cache or
/// saved credentials. Never put a full URL (which may be signed) in an error.
enum DeckPatchURL {
    static func parse(_ raw: String) throws -> URL {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 16_384, !text.contains("\\"),
              !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http","https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              let url = parts.url else { throw DeckFileError.message(deckText("请输入不含用户名和密码的 HTTP 或 HTTPS 直链。", "Enter a direct HTTP or HTTPS link without a username or password.")) }
        return url
    }

    static func redirect(from source: URL, to target: URL?) -> Bool {
        guard let target, (try? parse(target.absoluteString)) != nil else { return false }
        return source.scheme?.lowercased() == "http" || target.scheme?.lowercased() == "https"
    }

    static func name(_ suggested: String?, original: URL) -> String {
        for candidate in [suggested, original.lastPathComponent] {
            guard let candidate, !candidate.hasPrefix("."), candidate != "Unknown",
                  let valid = try? DeckFilePath.component(candidate) else { continue }
            return valid
        }
        return "download.bin"
    }

    /// URLSession delivers the reassembled file after a range resume. Reject
    /// a standalone partial body even if the server called it a success.
    static func validate(_ response: HTTPURLResponse, bytes: Int64) throws {
        guard bytes > 0 else { throw DeckFileError.message(deckText(deckText("服务器返回了空文件。", "The server returned an empty file."), "The server returned an empty file.")) }
        guard bytes <= DeckFileBatch.maxArchiveBytes else { throw DeckFileError.limit }
        let incomplete = DeckFileError.message(deckText("文件下载不完整，请重新下载。", "The download is incomplete. Download it again."))
        switch response.statusCode {
        case 200:
            if response.value(forHTTPHeaderField: "Content-Encoding") == nil,
               let length = response.value(forHTTPHeaderField: "Content-Length"),
               Int64(length) != bytes { throw incomplete }
        case 206:
            guard let field = response.value(forHTTPHeaderField: "Content-Range"),
                  field.lowercased().hasPrefix("bytes ") else { throw incomplete }
            let parts = field.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, Int64(parts[1]) == bytes else { throw incomplete }
            let range = parts[0].split(separator: "-", omittingEmptySubsequences: false)
            guard range.count == 2, let start = Int64(range[0]), (0..<bytes).contains(start),
                  Int64(range[1]) == bytes - 1 else { throw incomplete }
        default:
            throw DeckFileError.message(deckText("服务器返回 HTTP \(response.statusCode)。请检查下载地址或刷新发布页。", "The server returned HTTP \(response.statusCode). Check the URL or refresh the release page."))
        }
    }
}

final class DeckDownloadedFile: Sendable {
    let name: String
    let url: URL
    let sha256: String
    let size: Int64
    let identity: DeckFileStamp

    init(temporary: URL, name: String, canceled: () -> Bool) throws {
        self.name = try DeckFilePath.component(name)
        // The HTTP filename is for display and the save dialog only.
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("GLaDiOS-" + UUID().uuidString)
        try FileManager.default.moveItem(at: temporary, to: target)
        do {
            let file = try FileHandle(forReadingFrom: target)
            defer { try? file.close() }
            let stamp = try DeckFileStamp.read(file.fileDescriptor)
            guard !stamp.directory, stamp.size > 0 else { throw DeckFileError.message(deckText(deckText("服务器返回了空文件。", "The server returned an empty file."), "The server returned an empty file.")) }
            var hash = SHA256()
            try DeckFileRoot.forEachChunk(of: file, sizeHint: stamp.size) { block in
                if canceled() { throw CancellationError() }
                hash.update(bufferPointer: block)
            }
            guard try DeckFileStamp.read(file.fileDescriptor) == stamp else { throw DeckFileError.changed }
            self.url = target
            identity = stamp
            size = stamp.size
            sha256 = hash.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            _ = unlink(target.path)
            throw error
        }
    }

    func stage(_ batch: DeckFileBatch, into folder: DeckFilePath, as name: String) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try DeckFileStamp.read(file.fileDescriptor) == identity else { throw DeckFileError.changed }
        try batch.file(folder.child(name), size: size) { output in
            var hash = SHA256()
            var count: Int64 = 0
            try DeckFileRoot.forEachChunk(of: file, sizeHint: size) { block in
                try Task.checkCancellation()
                hash.update(bufferPointer: block)
                try output.write(contentsOf: block)
                count += Int64(block.count)
                batch.progress(count)
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha256
                else { throw DeckFileError.changed }
        }
    }

    deinit { _ = unlink(url.path) }
}

final class DeckPatchDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case progress(Int64, Int64)
        case hashing
        case ready(DeckDownloadedFile)
        case paused(Data?)
        case failed(String, Data?)
    }
    private let event: @Sendable (Event) -> Void
    private let lock = NSLock()
    private let url: URL
    private enum Phase { case idle, downloading, pausing, checking, finished }
    private var phase = Phase.idle
    private var active: URLSessionDownloadTask?
    // Called by URLSession's serial delegate queue only.
    private var lastReport = ContinuousClock.now
    private var redirects = 0
    private var secure: Bool

    init(url: URL, event: @escaping @Sendable (Event) -> Void) throws {
        self.url = try DeckPatchURL.parse(url.absoluteString)
        self.secure = url.scheme?.lowercased() == "https"
        self.event = event
    }

    func start(resume: Data? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 24 * 60 * 60
        // Even a canceled, never-resumed task can call didCompleteWithError.
        let download: (URLSession, URLSessionDownloadTask)? = lock.withLock {
            guard phase == .idle else { return nil }
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            let task = resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
            active = task
            phase = .downloading
            return (session, task)
        }
        guard let (session, task) = download else { return }
        task.resume()
        session.finishTasksAndInvalidate()
    }

    func cancel() {
        let task = lock.withLock {
            phase = .finished
            defer { active = nil }
            return active
        }
        task?.cancel()
    }

    func pause() {
        let task: URLSessionDownloadTask? = lock.withLock {
            guard phase == .downloading else { return nil }
            phase = .pausing
            return active
        }
        task?.cancel(byProducingResumeData: { [weak self] data in self?.end(.paused(data)) })
    }

    private func end(_ result: Event) {
        let send = lock.withLock { () -> Bool in
            guard phase != .finished else { return false }
            if phase == .pausing {
                guard case .paused = result else { return false }
            }
            phase = .finished
            active = nil
            return true
        }
        if send { event(result) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 12, let target = request.url,
              DeckPatchURL.redirect(from: response.url ?? url, to: target),
              !secure || target.scheme?.lowercased() == "https" else {
            end(.failed(deckText("重定向不安全或次数过多。请检查发布页。", "Unsafe or excessive redirects. Check the release page."), nil))
            completionHandler(nil)
            return
        }
        secure = target.scheme?.lowercased() == "https"
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        let now = ContinuousClock.now
        if max(written, expected) > DeckFileBatch.maxArchiveBytes {
            end(.failed(DeckFileError.limit.localizedDescription, nil))
            downloadTask.cancel()
        } else if now - lastReport >= .milliseconds(120) {
            lastReport = now
            if lock.withLock({ phase == .downloading }) { event(.progress(written, expected)) }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Either pause owns the resume callback, or the complete file is ours to check.
        guard lock.withLock({
            guard phase == .downloading else { return false }
            phase = .checking
            return true
        }) else { return }
        guard let response = downloadTask.response as? HTTPURLResponse else {
            end(.failed(deckText("服务器没有返回文件。", "The server didn’t return a file."), nil))
            return
        }
        do {
            let info = try location.resourceValues(forKeys: [.fileSizeKey])
            try DeckPatchURL.validate(response, bytes: Int64(info.fileSize ?? 0))
        } catch { end(.failed(DeckFileError.text(error), nil)); return }
        guard !["text/html","application/xhtml+xml"].contains(response.mimeType ?? "") else {
            end(.failed(deckText("链接指向网页。请在发布页复制附件的下载链接。", "This link opens a web page. Copy the asset’s download link from the release page."), nil))
            return
        }
        guard lock.withLock({ phase == .checking }) else { return }
        event(.hashing)
        do {
            let name = DeckPatchURL.name(response.suggestedFilename, original: url)
            let file = try DeckDownloadedFile(temporary: location, name: name) { self.lock.withLock { self.phase == .finished } }
            end(.ready(file))
        } catch { end(.failed(DeckFileError.text(error),nil)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let reason: String
        switch (error as NSError).code {
        case NSURLErrorNotConnectedToInternet: reason = deckText("设备未联网，请恢复连接后重试。", "You’re offline. Reconnect and try again.")
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            reason = deckText("系统限制了此 HTTP 地址，请使用 HTTPS 或通过 Safari 下载后导入。", "The system blocked this HTTP link. Use HTTPS or download with Safari and import the file.")
        case NSURLErrorServerCertificateUntrusted, NSURLErrorSecureConnectionFailed:
            reason = deckText("安全连接失败。请核对下载域名与证书。", "Secure connection failed. Check the download domain and certificate.")
        case NSURLErrorCannotWriteToFile: reason = DeckFileError.space.localizedDescription
        default: reason = deckText("下载中断。请检查网络和可用空间后重试。", "Download interrupted. Check your connection and free space, then try again.")
        }
        end(.failed(reason, (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data))
    }
}
