import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 装着网站的那一个网页视图，以及它现在能不能看。
@MainActor @Observable
final class WebShell: NSObject {
    enum Phase { case loading, ready, failed }

    private(set) var phase = Phase.loading
    /// 最近一次没打开的原因，排查用，不给用户看。
    @ObservationIgnored private(set) var problem = ""
    @ObservationIgnored let web: WKWebView
    @ObservationIgnored var downloads: [ObjectIdentifier: URL] = [:]
    /// 网页打开好了。每次整页打开都会叫一次。
    @ObservationIgnored var loaded: () -> Void = {}
    /// App 自己正在录音。这时网页要用麦克风一律不给。
    @ObservationIgnored var microphoneTaken: () -> Bool = { false }
    @ObservationIgnored private var missing = false
    @ObservationIgnored private var gone = false
    /// 第一次打开哪一页。
    @ObservationIgnored private var first = Site.home

    override init() {
        let configuration = WKWebViewConfiguration()
        // 网站登记成 App 的专属域名（Info.plist 的 WKAppBoundDomains）以后，
        // 它的 Service Worker 才能在 iPhone 的 App 里用，断网时才打得开。
        configuration.limitsNavigationsToAppBoundDomains = true
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        // 网站的接口文档会点进纯文本页，那里没有返回按钮，靠侧滑回来。
        web.allowsBackForwardNavigationGestures = true
        #if DEBUG
        web.isInspectable = true
        #endif
    }

    /// 打开网站，或者重新打开。要接的东西都接好以后再叫它。
    func open() {
        phase = .loading
        missing = false
        gone = false
        web.load(URLRequest(url: first))
    }

    /// 换到某一页。能点网页自己的按钮就点，不整页重来：没存的字、看到哪里了，都还在。
    func show(_ page: String) {
        guard phase == .ready else {
            first = Site.page(page)
            if web.url != nil { open() }
            return
        }
        let button = page == "focus" ? "[data-action=\"focus-open\"]" : ".mobile-nav [data-nav=\"\(page)\"]"
        web.evaluateJavaScript("(() => { const button = document.querySelector('\(button)'); if (button) button.click(); else location.assign('/?page=\(page)'); })()")
    }

    /// 网页到了，但它的脚本没到，等于没打开。
    func incomplete() {
        missing = true
        problem = "app.js"
        if phase == .ready { phase = .failed }
    }

    func openOutside(_ url: URL) {
        guard Site.opensOutside(url) else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    private func failed(_ error: any Error) {
        let reason = error as NSError
        // 自己取消的跳转（外部链接、连点两次、转成下载、下面拦下的报错页）不算连不上。
        if reason.domain == NSURLErrorDomain && reason.code == NSURLErrorCancelled { return }
        if reason.domain == "WebKitErrorDomain" && reason.code == 102 { return }
        problem = "\(reason.domain) \(reason.code)"
        phase = .failed
    }
}

extension WebShell: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        // 带 download 的链接要明说是下载，不然整个工作台会被换成那个文件。blob: 是网页自己在内存里拼的文件。
        if navigationAction.shouldPerformDownload { return Site.owns(url) || url.scheme == "blob" ? .download : .cancel }
        if Site.owns(url) { return .allow }
        if navigationAction.navigationType == .linkActivated { openOutside(url) }
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let http = navigationResponse.response as? HTTPURLResponse
        // 网站自己出错（5xx）时，WebKit 照样算“打开了”，会把报错文字当成页面。
        if navigationResponse.isForMainFrame, let http, http.statusCode >= 500 {
            if phase != .ready {
                problem = "HTTP \(http.statusCode)"
                phase = .failed
            }
            return .cancel
        }
        let attached = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        return attached || !navigationResponse.canShowMIMEType ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        phase = missing ? .failed : .ready
        first = Site.home
        loaded()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // 已经有页面在用时，某次跳转没成功，原来的页面还在，不盖住它。
        if phase != .ready { failed(error) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { failed(error) }

    /// 系统把网页关了，锁屏录几个小时时很常见。App 在前面就马上重开，不在前面就等回来再说，省电。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        #if os(iOS)
        gone = UIApplication.shared.applicationState != .active
        if gone { return }
        #endif
        open()
    }

    /// 回到前台。
    func comeBack() { if gone { open() } }
}

struct ShellView: View {
    let shell: WebShell

    var body: some View {
        ZStack {
            Rectangle().fill(.background).ignoresSafeArea()
            WebContainer(web: shell.web)
                #if os(iOS)
                // 网站自己会让开刘海、底部横条和键盘。
                .ignoresSafeArea()
                #endif
                .opacity(shell.phase == .failed ? 0 : 1)
            if shell.phase == .failed {
                VStack(spacing: 12) {
                    Text("暂时连不上好多鱼").font(.headline)
                    Text("检查网络后再试。第一次使用要先联网打开一次。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("再试一次") { shell.open() }.buttonStyle(.borderedProminent)
                }
                .padding(24)
            }
        }
        #if DEBUG
        .task { await Probe.run(shell) }
        #endif
    }
}

#if os(iOS)
private struct WebContainer: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
private struct WebContainer: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
