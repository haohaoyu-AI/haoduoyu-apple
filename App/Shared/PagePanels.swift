import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 网页自己弹不出来的东西：确认框、改名框、选文件、新窗口、用麦克风。
extension WebShell: WKUIDelegate {
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await ask(prompt, field: defaultText ?? "")
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await tell(message)
    }

    /// 系统问过一次“允许使用麦克风”就够了，网页不再另问一遍。别的网站和摄像头一律不给。
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard type == .microphone, frame.isMainFrame, !microphoneTaken(), let page = webView.url, Site.owns(page) else { return .deny }
        return .grant
    }

    /// 网页要开新窗口：自己的页面在原处打开，别的交给系统浏览器。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if Site.owns(url) { webView.load(navigationAction.request) } else { openOutside(url) }
        return nil
    }

    #if os(macOS)
    /// iPhone 上网页会自己弹出选文件的界面，Mac 上要由 App 来弹。
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        guard let window = web.window else { return nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }
    #endif

    // MARK: 弹框

    func tell(_ message: String) async { _ = await ask(message, onlyOne: true) }

    /// 点“取消”回答 nil。field 不是 nil 时带一个输入框，回答里面的字。
    func ask(_ message: String, field: String? = nil, hint: String = "", yes: String = "好", onlyOne: Bool = false) async -> String? {
        #if os(iOS)
        guard let host = topController else { return nil }
        return await withCheckedContinuation { answer in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            if let field {
                alert.addTextField {
                    $0.text = field
                    $0.placeholder = hint
                }
            }
            if !onlyOne { alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in answer.resume(returning: nil) }) }
            alert.addAction(UIAlertAction(title: yes, style: .default) { [weak alert] _ in
                answer.resume(returning: alert?.textFields?.first?.text ?? "")
            })
            host.present(alert, animated: true)
        }
        #else
        guard let window = web.window else { return nil }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: yes)
        if !onlyOne { alert.addButton(withTitle: "取消") }
        let input = NSTextField(string: field ?? "")
        input.placeholderString = hint
        if field != nil {
            input.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = input
            alert.window.initialFirstResponder = input
        }
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn ? input.stringValue : nil
        #endif
    }

    #if os(iOS)
    /// 已经弹着别的东西时，新的要弹在它上面，不然系统会直接丢掉，网页就一直等着。
    var topController: UIViewController? {
        var top = web.window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
    #endif
}
