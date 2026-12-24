import Network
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
    /// 没打开的原因：没网、网站没回应、网页到了却一直没画出来。
    enum Failure { case offline, site, stuck }

    private(set) var phase = Phase.loading
    private(set) var failure: Failure?
    /// 网页现在是什么样，由 shell.js 报来：waiting 还没画出来，workspace 工作台，login 登录，setup 第一次设置，error 网站自己的报错页。
    private(set) var view = "waiting"
    /// 网页的底色，时钟后面那一条跟着它走。
    private(set) var color = UserDefaults.standard.string(forKey: "page-color") ?? "#f7f6f2"
    private(set) var online = true
    /// 正在下载的一批。
    var batch: DownloadBatch?

    /// 最近一次没打开的原因，排查用，不给用户看。
    @ObservationIgnored private(set) var problem = ""
    @ObservationIgnored let web: WKWebView
    /// 网页打开好了。每次整页打开都会叫一次。
    @ObservationIgnored var loaded: () -> Void = {}
    /// App 自己正在录音。这时网页要用麦克风一律不给。
    @ObservationIgnored var microphoneTaken: () -> Bool = { false }
    /// 网页要用麦克风，系统没给。
    @ObservationIgnored var microphoneDenied: () -> Void = {}
    /// 排在 shell.js 后面的脚本。
    @ObservationIgnored var scripts: [WKUserScript] = [] { didSet { install() } }
    @ObservationIgnored var cards: [PageCard] = [] { didSet { install() } }
    /// 点了我们卡片上的按钮：哪张卡、哪一行。
    @ObservationIgnored var cardTapped: (String, String) -> Void = { _, _ in }
    /// 正等着人回答的弹框。
    @ObservationIgnored var question: Question?
    /// 每个下载存到哪里。
    @ObservationIgnored var targets: [ObjectIdentifier: URL] = [:]
    @ObservationIgnored var settling: Task<Void, Never>?

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var patience: Task<Void, Never>?
    @ObservationIgnored private var tries = 0
    /// 这个页面里的 shell.js 跑起来了。
    @ObservationIgnored private var scripted = false
    /// 网页进程不在了，等回到前台再开。
    @ObservationIgnored private var gone = false
    @ObservationIgnored private var deaths: [Date] = []
    @ObservationIgnored private var leftAt: Date?
    @ObservationIgnored private var answeredAt = Date.distantPast
    @ObservationIgnored private var triedVersion = ""
    /// 第一次打开哪一页。
    @ObservationIgnored private var first = Site.home

    override init() {
        let configuration = WKWebViewConfiguration()
        // 网站登记成 App 的专属域名（Info.plist 的 WKAppBoundDomains）以后，
        // 它的 Service Worker 才能在 iPhone 的 App 里用，断网时才打得开。
        configuration.limitsNavigationsToAppBoundDomains = true
        // 按住说话时，字是边说边出的，声音要在松手之前就能放。
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #if os(iOS)
        // 待办里的数字和日期不要自己变成链接。
        configuration.dataDetectorTypes = []
        #endif
        #if DEBUG && os(macOS)
        Probe.fakeMicrophone(configuration)
        #endif
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsLinkPreview = false
        configuration.userContentController.add(PageInbox(shell: self), name: "haoduoyuPage")
        #if os(iOS)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.keyboardDismissMode = .interactive
        #endif
        #if DEBUG
        web.isInspectable = true
        checkDelegateNames()
        #endif
        try? FileManager.default.removeItem(at: Self.downloadFolder)
        install()
        monitor.pathUpdateHandler = { [weak self] path in
            let now = path.status == .satisfied
            MainActor.assumeIsolated { self?.networkChanged(now) }
        }
        monitor.start(queue: .main)
    }

    // MARK: 打开

    /// 打开网站，或者人点了“重试”。要接的东西都接好以后再叫它。
    func open() {
        phase = .loading
        failure = nil
        tries = 0
        load()
    }

    /// 自己悄悄重试时不改 phase，“打不开”的说明要一直留到网页真的出来。
    private func load() {
        retry?.cancel()
        gone = false
        web.load(URLRequest(url: first))
        waitForView()
    }

    /// 换到某一页。能点网页自己的按钮就点，不整页重来：没存的字、看到哪里了，都还在。
    func show(_ page: String) {
        // 先记着要去哪：网页进程可能已经不在了，重开时就直接去那一页。
        first = Site.page(page)
        guard phase == .ready, !gone else {
            if gone { reopen() } else if web.url != nil { load() }
            return
        }
        let button = page == "focus" ? "[data-action=\"focus-open\"]" : ".mobile-nav [data-nav=\"\(page)\"]"
        web.evaluateJavaScript("(() => { const button = document.querySelector('\(button)'); if (button) button.click(); else location.assign('/?page=\(page)'); })()") { [weak self] _, error in
            if error == nil { self?.first = Site.home }
        }
    }

    func openOutside(_ url: URL) {
        guard Site.opensOutside(url) else { return }
        #if os(iOS)
        UIApplication.shared.open(url) { [weak self] opened in if !opened { Task { await self?.tell("没有可打开此链接的应用。") } } }
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    private func isReady() {
        phase = .ready
        failure = nil
        tries = 0
        first = Site.home
        retry?.cancel()
        patience?.cancel()
    }

    private func fail(_ why: Failure, _ reason: String) {
        problem = reason
        failure = why
        phase = .failed
        retry?.cancel()
        // 没网的等网络回来。卡住的不重来：网很慢时，重来会把下好的都扔掉，网页一出来说明自己会收走。
        guard why == .site else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds([5, 10, 20, 30][min(self?.tries ?? 0, 3)]))
            guard let self, !Task.isCancelled, phase == .failed else { return }
            tries += 1
            load()
        }
    }

    /// 网页到了，却一直停在等待标志上：下载停了还等 15 秒，再慢也不超过一分钟。
    private func waitForView() {
        patience?.cancel()
        patience = Task { [weak self] in
            for second in 1...60 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, view == "waiting" else { return }
                if second >= 15, !web.isLoading { break }
            }
            guard let self, !Task.isCancelled, view == "waiting", phase != .failed else { return }
            fail(.stuck, "网页没画出来")
        }
    }

    private func networkChanged(_ now: Bool) {
        let back = now && !online
        online = now
        guard back else { return }
        if phase == .failed, failure != .stuck { load() }
        // 网页听到这个会把断网时存着的东西发出去。
        if phase == .ready { web.evaluateJavaScript("dispatchEvent(new CustomEvent('haoduoyu:native-online', {detail: {protocol: 1, reason: 'network-restored'}}))") }
    }

    private func failed(_ error: any Error) {
        let reason = error as NSError
        // 自己取消的跳转（外部链接、连点两次、转成下载、下面拦下的报错页）算不上打不开。
        if reason.domain == NSURLErrorDomain && reason.code == NSURLErrorCancelled { return }
        if reason.domain == "WebKitErrorDomain" && reason.code == 102 { return }
        // 已经有页面在用时，某次跳转没成功，原来的页面还在，不盖住它。
        if phase == .ready, view != "waiting" { return }
        fail(online ? .site : .offline, "\(reason.domain) \(reason.code)")
    }

    // MARK: 和网页说话

    private func install() {
        #if os(iOS)
        let platform = "ios", size = Self.textPercent
        #else
        let platform = "macos", size = 100
        #endif
        struct Setup: Encodable { let platform: String, textPercent: Int, cards: [PageCard] }
        let page = web.configuration.userContentController
        page.removeAllUserScripts()
        page.addUserScript(PageScript.load("shell", ["SHELL": Setup(platform: platform, textPercent: size, cards: cards)]))
        for script in scripts { page.addUserScript(script) }
    }

    #if os(iOS)
    /// 系统里调的字号，换算成网页的百分比。再大底栏和日期卡会排不下。
    static var textPercent: Int {
        let scale = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17) / 17
        return min(135, max(85, Int((scale * 20).rounded()) * 5))
    }

    func textSizeChanged() {
        install()
        send("textSize(\(Self.textPercent))")
    }
    #endif

    /// 叫 shell.js 办一件事。没有回答、出错，都当“不知道”。
    @discardableResult
    func call(_ what: String) async -> Any? { try? await web.callAsyncJavaScript("return await window.__haoduoyuShell?.\(what)", contentWorld: .page) }

    /// 叫一声就行，不等回答。
    func send(_ what: String) { Task { _ = await call(what) } }

    /// 返回上一层。先收起最上面的东西，已经在首页就什么也不做。
    func goBack() { send("back()") }

    func heard(_ action: String, _ fields: [String: Any]) {
        switch action {
        case "start":
            scripted = true
            // 换了一页，上一页排着的下载不会再来了。
            downloadsQueued(left: 0, more: false)
            view = "waiting"
            if phase == .ready { waitForView() }
        case "state":
            view = fields["view"] as? String ?? "waiting"
            if let found = fields["color"] as? String, found.hasPrefix("#"), found != color {
                color = found
                UserDefaults.standard.set(found, forKey: "page-color")
            }
            if view != "waiting" { isReady() } else if phase == .ready { waitForView() }
        case "broken":
            // 网页到了，它的脚本或样式没到，等于没打开。
            if view == "waiting" { fail(online ? .site : .offline, fields["part"] as? String == "script" ? "app.js" : "样式") }
        case "mic-denied": microphoneDenied()
        case "card": cardTapped(fields["card"] as? String ?? "", fields["row"] as? String ?? "")
        case "downloads": downloadsQueued(left: fields["left"] as? Int ?? 0, more: fields["more"] as? Bool ?? false)
        case "haptic":
            #if os(iOS)
            if fields["kind"] as? String == "alarm" { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            else { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            #endif
            break
        default: break
        }
    }

    // MARK: 离开和回来

    func leave() {
        leftAt = .now
        #if os(iOS)
        // 按着说话时切走或锁屏：给网页一点时间，把说到这里的存好。
        guard web.microphoneCaptureState != .none else { return }
        let time = BackgroundTime("存下语音")
        Task {
            for _ in 0..<22 where web.microphoneCaptureState != .none { try? await Task.sleep(for: .seconds(1)) }
            try? await Task.sleep(for: .seconds(3))
            time.giveBack()
        }
        #endif
    }

    /// 回到前台。网页进程没了就重开；还在的话问一声，三秒没回答也算没了，WebKit 有时会留下一张白页。
    func comeBack() {
        if gone { return reopen() }
        guard phase == .ready, question == nil else { return }
        let asked = Date.now, away = leftAt.map { asked.timeIntervalSince($0) } ?? 0
        leftAt = nil
        Task {
            guard await call("report()") != nil else { return }
            answeredAt = .now
            if away > 120 { await follow() }
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            if answeredAt < asked, question == nil, phase == .ready { reopen() }
        }
    }

    private func reopen() {
        gone = false
        // 网页进程在后台没了以后，web.url 是空的，停在哪一页要看历史记录。
        guard first == Site.home, let url = web.url ?? web.backForwardList.currentItem?.url, Site.isWorkbench(url) else { return open() }
        // 不能绕过 Service Worker 去重载，断网时会什么都没有。
        guard web.reload() != nil else { return open() }
        waitForView()
    }

    /// 网站发了新版：没在录、没在写、没开着面板，才换过去。同一版只试一次。
    private func follow() async {
        guard phase == .ready, view == "workspace", batch == nil, !microphoneTaken(),
              let row = await call("shells(false)") as? [String: Any], let next = row["active"] as? String, !next.isEmpty,
              next != row["page"] as? String, next != triedVersion, await call("blocker()") as? String == "", await call("flush()") as? Bool == true else { return }
        guard phase == .ready, question == nil, batch == nil, !microphoneTaken() else {
            await call("resume()")
            return
        }
        triedVersion = next
        web.reload()
    }

    /// 退出登录：弹着的框、分享面板、下好的文件都收走。
    func putAway() {
        question?.answer(nil)
        cancelDownloads()
        #if os(iOS)
        web.window?.rootViewController?.dismiss(animated: false)
        #endif
        try? FileManager.default.removeItem(at: Self.downloadFolder)
    }

    #if DEBUG
    /// 这些方法名错一个字，编译照样通过，系统却不会来叫。测试版一开就核对。
    private func checkDelegateNames() {
        for name in ["webView:decidePolicyForNavigationAction:decisionHandler:", "webView:decidePolicyForNavigationResponse:decisionHandler:",
                     "webView:navigationAction:didBecomeDownload:", "webView:navigationResponse:didBecomeDownload:",
                     "webView:didFinishNavigation:", "webView:didFailProvisionalNavigation:withError:", "webView:didFailNavigation:withError:",
                     "webViewWebContentProcessDidTerminate:", "webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:",
                     "webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:",
                     "webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:",
                     "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:",
                     "webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:",
                     "download:decideDestinationUsingResponse:suggestedFilename:completionHandler:", "downloadDidFinish:", "download:didFailWithError:resumeData:"]
        where !responds(to: NSSelectorFromString(name)) { fatalError("系统不认得 " + name) }
    }
    #endif
}

/// 收 shell.js 的话。网页视图会一直拿着它，所以它不能反过来拿着外壳不放。
@MainActor
private final class PageInbox: NSObject, WKScriptMessageHandler {
    private weak var shell: WebShell?
    init(shell: WebShell) { self.shell = shell }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let page = message.webView?.url, Site.owns(page),
              let fields = message.body as? [String: Any], let action = fields["action"] as? String else { return }
        shell?.heard(action, fields)
    }
}

extension WebShell: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        // 带 download 的链接要明说是下载，不然整个工作台会被换成那个文件。blob: 是网页自己在内存里拼的文件。
        if navigationAction.shouldPerformDownload {
            if Site.owns(url) || url.scheme == "blob" { return .download }
            Task { await tell("这个文件不是好多鱼网站自己的，已拦下，没有下载。") }
            return .cancel
        }
        // 只有首页是工作台。接口文档、隐私说明这些纯文字的页面没有返回按钮，交给浏览器看。
        if Site.isWorkbench(url) || Site.owns(url) && url.path().hasPrefix("/api/") { return .allow }
        if navigationAction.navigationType == .linkActivated { openOutside(url) }
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let http = navigationResponse.response as? HTTPURLResponse
        // 网站自己出错（5xx）时，WebKit 照样算“打开了”，会把报错文字当成页面。
        if navigationResponse.isForMainFrame, let http, http.statusCode >= 500 {
            if phase != .ready || view == "waiting" { fail(.site, "HTTP \(http.statusCode)") }
            return .cancel
        }
        let attached = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        return attached || !navigationResponse.canShowMIMEType ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { started(download) }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { started(download) }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { scripted = false }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 平时等 shell.js 说“画出来了”才算打开。万一它没跑起来，退回老办法，不能把好好的网页一直盖着。
        if !scripted { isReady() }
        loaded()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { failed(error) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { failed(error) }

    /// 系统把网页关了，锁屏录几个小时时很常见。App 在前面就马上重开，不在前面等回来再说。一分钟里连着四次，就先停一停。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        question?.answer(nil)
        view = "waiting"
        deaths = deaths.filter { Date.now.timeIntervalSince($0) < 60 } + [.now]
        if deaths.count >= 4 { return fail(.site, "网页连着停了 \(deaths.count) 次") }
        #if os(iOS)
        if UIApplication.shared.applicationState != .active {
            gone = true
            return
        }
        #endif
        reopen()
    }
}
