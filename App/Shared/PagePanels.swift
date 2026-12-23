import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 一个等着人回答的弹框。网页在得到回答之前是停住的，所以每一条路都要答，而且只答一次。
@MainActor
final class Question {
    let message: String
    let field: String?
    /// 收起弹框。
    var close: () -> Void = {}
    private var waiting: CheckedContinuation<String?, Never>?

    init(_ message: String, field: String?, _ waiting: CheckedContinuation<String?, Never>) {
        self.message = message
        self.field = field
        self.waiting = waiting
    }

    /// nil 是“取消”。
    func answer(_ text: String?) {
        guard let waiting else { return }
        self.waiting = nil
        waiting.resume(returning: text)
        close()
    }
}

/// 网页自己弹不出来的东西：确认框、改名框、选文件、新窗口、用麦克风。
extension WebShell: WKUIDelegate {
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message, field: nil) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await ask(prompt, field: defaultText ?? "")
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await tell(message)
    }

    /// 系统问过一次“允许使用麦克风”就够了，网页不再另问一遍。App 自己在录音时不给，别的网站和摄像头一律不给。
    /// 方法名是苹果给异步写法另起的，和文档里回调写法的名字不一样，写错了不会报错，只是永远不会被叫到。
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
                 type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard type == .microphone, frame.isMainFrame, !microphoneTaken(), let page = webView.url, Site.owns(page) else { return .deny }
        return .grant
    }

    /// 网页要开新窗口：工作台在原处打开，别的交给系统浏览器。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if Site.isWorkbench(url) { webView.load(navigationAction.request) } else { openOutside(url) }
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

    func tell(_ message: String) async { _ = await ask(message, field: nil, onlyOne: true) }

    /// 点“取消”回答 nil。field 不是 nil 时带一个输入框，回答里面的字，空的也算回答。
    func ask(_ message: String, field: String?, hint: String = "", yes: String = "好", onlyOne: Bool = false) async -> String? {
        // 一次只问一个。后来的等前一个答完。
        while question != nil {
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return nil }
        }
        #if os(iOS)
        guard let host = topController else { return nil }
        let text: String? = await withCheckedContinuation { waiting in
            let asked = Question(message, field: field, waiting)
            question = asked
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            if let field {
                alert.addTextField {
                    $0.text = field
                    $0.placeholder = hint
                }
            }
            // 人自己点的，弹框已经在收了，不用再收一次。
            let reply = { (text: String?) in
                asked.close = {}
                asked.answer(text)
            }
            if !onlyOne { alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in reply(nil) }) }
            alert.addAction(UIAlertAction(title: yes, style: .default) { [weak alert] _ in reply(alert?.textFields?.first?.text ?? "") })
            asked.close = { [weak alert] in alert?.dismiss(animated: true) }
            host.present(alert, animated: true)
            // 系统不肯弹（正在切换界面、App 不在前面）时不会报错，网页就永远停在那里。一秒后没见着，当作取消。
            Task { [weak alert] in
                try? await Task.sleep(for: .seconds(1))
                if alert?.viewIfLoaded?.window == nil { asked.answer(nil) }
            }
        }
        #else
        guard let window = web.window else { return nil }
        let text: String? = await withCheckedContinuation { waiting in
            let asked = Question(message, field: field, waiting)
            question = asked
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
            asked.close = { [weak window] in if let sheet = window?.attachedSheet { window?.endSheet(sheet) } }
            alert.beginSheetModal(for: window) {
                asked.close = {}
                asked.answer($0 == .alertFirstButtonReturn ? input.stringValue : nil)
            }
        }
        #endif
        question = nil
        return text
    }

    #if os(iOS)
    /// 已经弹着别的东西时，新的要弹在它上面，不然系统会直接丢掉。
    var topController: UIViewController? {
        var top = web.window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
    #endif
}
