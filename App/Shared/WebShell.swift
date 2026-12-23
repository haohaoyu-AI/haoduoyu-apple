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

    init(home: URL) {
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
        web.load(URLRequest(url: home))
    }

    func reload() {
        phase = .loading
        web.load(URLRequest(url: Site.home))
    }

    private func openOutside(_ url: URL) {
        guard Site.opensOutside(url) else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    private func failed(_ error: any Error) {
        let reason = error as NSError
        // 自己取消的跳转（外部链接、连点两次、下面拦下的报错页）不算连不上。
        if reason.domain == NSURLErrorDomain && reason.code == NSURLErrorCancelled { return }
        if reason.domain == "WebKitErrorDomain" && reason.code == 102 { return }
        problem = "\(reason.domain) \(reason.code)"
        phase = .failed
    }
}

extension WebShell: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        // 下载还没做。放行的话，整个工作台会被换成一个音频或表格文件。
        if navigationAction.shouldPerformDownload { return .cancel }
        if Site.owns(url) { return .allow }
        if navigationAction.navigationType == .linkActivated { openOutside(url) }
        return .cancel
    }

    /// 网站自己出错（5xx）时，WebKit 照样算“打开了”，会把报错文字当成页面。
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse, http.statusCode >= 500 {
            if phase != .ready {
                problem = "HTTP \(http.statusCode)"
                phase = .failed
            }
            return .cancel
        }
        return navigationResponse.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { phase = .ready }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // 已经有页面在用时，某次跳转没成功，原来的页面还在，不盖住它。
        if phase != .ready { failed(error) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { reload() }

    /// 网页要开新窗口：自己的页面在原处打开，别的交给系统浏览器。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if Site.owns(url) { webView.load(navigationAction.request) } else { openOutside(url) }
        return nil
    }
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
                    Button("再试一次") { shell.reload() }.buttonStyle(.borderedProminent)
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
