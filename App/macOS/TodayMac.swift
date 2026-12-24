import Foundation
import WebKit

extension Today {
    /// Mac 上只有 App 这一个进程，没有小组件。待办的副本放在 App 自己的文件夹里。
    static let shared: Today = {
        // Mac 上的“应用支持”文件夹是所有应用共用的，要先进自己的那一格。
        let home = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "xyz.haoduoyu.apple", directoryHint: .isDirectory)
        let site = SiteClient(origin: Site.origin.absoluteString, patience: 8)
        return Today(files: TodayFiles(folder: home.appending(path: "today", directoryHint: .isDirectory)), box: .memory(), site: site)
    }()
}

extension LoginBox {
    /// 登录只放在内存里，退出 App 就没了，下次打开再从网页现取。
    /// iPhone 上存钥匙串，是因为小组件要单独用；Mac 上没有这个需要，也就不多存一份。
    static func memory() -> LoginBox {
        let kept = Kept()
        return LoginBox(read: { kept.login.map(Found.login) ?? .nothing }, write: { kept.login = $0 }, clear: { kept.login = nil })
    }

    private final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var value: SiteLogin?
        var login: SiteLogin? {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }
}

/// 网页里登录的是谁，菜单栏那份待办就读谁的。网页登录、退出都会改 cookie，这里听着。
@MainActor
final class LoginWatch: NSObject, WKHTTPCookieStoreObserver {
    /// 核对完了：登录可能变了，也可能没变。
    var changed: () -> Void = {}

    private let web: WKWebView
    /// 网页至少完整打开过一次。在那之前读不到登录，不等于没登录。
    private var loaded = false
    private var waiting: Task<Void, Never>?

    init(web: WKWebView) {
        self.web = web
        super.init()
        web.configuration.websiteDataStore.httpCookieStore.add(self)
    }

    func pageLoaded() {
        loaded = true
        soon()
    }

    /// 由系统来叫。cookie 一变就来，连着变只核对一次。
    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        MainActor.assumeIsolated { soon() }
    }

    private func soon() {
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await settle()
        }
    }

    /// 现在就核对。还是同一个登录的话，Today 马上就回来，不联网。
    func settle() async {
        let token = await Self.token(web)
        guard token != nil || loaded else { return }
        if await Today.shared.bind(token) { await Today.shared.refresh() }
        changed()
    }

    /// 网页登录用的那一个 cookie。只取这一个，值不像样的不要。
    private static func token(_ web: WKWebView) async -> String? {
        let host = Site.origin.host() ?? ""
        let found = await web.configuration.websiteDataStore.httpCookieStore.allCookies().first {
            $0.name == "matrix_session" && ($0.domain == host || $0.domain == "." + host)
        }
        guard let value = found?.value, value.wholeMatch(of: /[0-9a-f]{64}/) != nil else { return nil }
        return value
    }
}
