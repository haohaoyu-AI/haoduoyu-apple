import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 一批下载。一条录音每 5 分钟一个文件，点一次“下载”就是好几个，要一起交给人，不能一个弹一次。
struct DownloadBatch {
    /// 网页那边还排着几个。
    var queued = 0
    /// 后面还有，只是还不知道有几个。
    var more = false
    var running: [WKDownload] = []
    var files: [URL] = []
    var lost = 0
    /// 网站不给的原因。一批只说一次。
    var refused = ""

    var text: String {
        let past = files.count + lost, total = past + running.count + queued
        if more { return past > 0 ? "已取好 \(past) 个，还在取…" : "正在取文件…" }
        return total > 1 ? "正在取第 \(min(total, past + 1)) 个，共 \(total) 个…" : "正在取文件…"
    }
}

/// 网页上的“下载音频”“导出”。iPhone 上都下好后弹出系统的分享面板，可以存到“文件”；Mac 上先问存到哪里。
extension WebShell: WKDownloadDelegate {
    static let downloadFolder = URL.temporaryDirectory.appending(path: "downloads", directoryHint: .isDirectory)

    /// 网页要连着下几个，由 shell.js 一个一个点。
    func downloadsQueued(left: Int, more: Bool) {
        if left > 0, batch == nil { batch = DownloadBatch() }
        batch?.queued = left
        batch?.more = more
        settleSoon()
    }

    func started(_ download: WKDownload) {
        download.delegate = self
        if batch == nil { batch = DownloadBatch() }
        batch?.running.append(download)
        if let queued = batch?.queued, queued > 0 { batch?.queued = queued - 1 }
        send("downloadStarted()")
    }

    func cancelDownloads() {
        guard let batch else { return }
        for download in batch.running { download.cancel(nil) }
        self.batch = nil
        send("dropDownloads()")
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            // 网站没给文件，给的是一段报错。不能把它当文件存下来。一条长录音有十几段，等一批都有了结果再一起说。
            batch?.lost += 1
            batch?.refused = http.statusCode == 401 ? "登录过期了，重新登录后再下载。" : "网站没给出这个文件，请稍后再试。"
            finished(download, nil)
            return nil
        }
        #if os(iOS)
        let folder = Self.downloadFolder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            finished(download, nil)
            return nil
        }
        let target = folder.appending(path: suggestedFilename)
        #else
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        guard let window = web.window, await panel.beginSheetModal(for: window) == .OK, let target = panel.url else {
            finished(download, nil)
            return nil
        }
        // 面板已经问过“要替换吗”，WebKit 不肯覆盖旧文件，先挪开。
        try? FileManager.default.removeItem(at: target)
        #endif
        targets[ObjectIdentifier(download)] = target
        return target
    }

    func downloadDidFinish(_ download: WKDownload) { finished(download, targets.removeValue(forKey: ObjectIdentifier(download))) }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        // 没给它地方存的（网站答了报错、人点了取消），也会走到这里，那时已经说过了。
        guard targets.removeValue(forKey: ObjectIdentifier(download)) != nil else { return }
        batch?.lost += 1
        finished(download, nil)
    }

    private func finished(_ download: WKDownload, _ file: URL?) {
        batch?.running.removeAll { $0 === download }
        if let file { batch?.files.append(file) }
        settleSoon()
    }

    /// 都停下来了，再等一小会儿：下一个可能马上就来。
    private func settleSoon() {
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled, let ready = batch, ready.running.isEmpty, ready.queued == 0, !ready.more else { return }
            batch = nil
            if ready.lost > 0 {
                await tell(!ready.files.isEmpty ? "有 \(ready.lost) 个文件没有下载完，其余的可以先保存。" : ready.refused.isEmpty ? "没下载完，请检查网络后再试。" : ready.refused)
            }
            #if os(iOS)
            guard !ready.files.isEmpty, let host = topController else { return }
            let share = UIActivityViewController(activityItems: ready.files, applicationActivities: nil)
            // 存好或者取消以后，临时的那一份马上删掉。
            share.completionWithItemsHandler = { _, _, _, _ in for file in ready.files { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }
            host.present(share, animated: true)
            #endif
        }
    }
}
