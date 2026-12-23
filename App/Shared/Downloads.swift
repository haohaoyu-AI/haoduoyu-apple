import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 网页上的“下载音频”“导出”。iPhone 上下好后弹出系统的分享面板，可以存到“文件”；Mac 上先问存到哪里。
extension WebShell: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            // 网站没给文件，给的是一段报错。不能把它当文件存下来。
            await tell(http.statusCode == 401 ? "登录过期了，重新登录后再下载。" : "网站没给出这个文件，请稍后再试。")
            return nil
        }
        #if os(iOS)
        let folder = URL.temporaryDirectory.appending(path: "downloads/" + UUID().uuidString, directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let target = folder.appending(path: suggestedFilename)
        #else
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        guard let window = web.window, await panel.beginSheetModal(for: window) == .OK, let target = panel.url else { return nil }
        // 面板已经问过“要替换吗”，WebKit 不肯覆盖旧文件，先挪开。
        try? FileManager.default.removeItem(at: target)
        #endif
        downloads[ObjectIdentifier(download)] = target
        return target
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        #if os(iOS)
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        topController?.present(share, animated: true)
        #endif
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard downloads.removeValue(forKey: ObjectIdentifier(download)) != nil else { return }
        Task { await tell("没下载完，请检查网络后再试。") }
    }
}
