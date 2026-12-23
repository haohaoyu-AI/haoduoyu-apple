import AVFAudio
import SwiftUI
import WebKit

@main
struct HaoduoyuApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    private let phone = PhoneApp.shared

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let page = ProcessInfo.processInfo.environment["HDY_WIDGET_GALLERY"].flatMap(Int.init) { Gallery(page: page) } else { shell }
            #else
            shell
            #endif
        }
        .onChange(of: scenePhase) { _, now in
            if now == .active { phone.appear() }
            if now == .background { phone.leave() }
        }
    }

    private var shell: some View { ShellView(shell: phone.shell).onOpenURL { if let route = Route($0) { phone.go(route) } } }
}

/// iPhone 版的各部分在这里接到一起：网页、录音、上传、小组件。
@MainActor
final class PhoneApp {
    static let shared = PhoneApp()

    let shell = WebShell()
    private var recording: RecordingBridge?
    private let today = TodaySurface.shared
    private let life = BuildLife(Bundle.main.infoDictionary?["HDYBuildTime"] as? String ?? "")
    private var opened = false
    /// 网页至少完整打开过一次。在那之前读不到登录，不等于没登录。
    private var loaded = false

    private init() {
        let web = shell.web
        // 存不了录音时不接录音，网站仍然能用它自己的录法。
        if let store = try? TakeStore(root: URL.applicationSupportDirectory.appending(path: "Recordings", directoryHint: .isDirectory)) {
            let reminders = Reminders()
            let bridge = RecordingBridge(shell: shell, store: store, recorder: Recorder(store: store, source: Self.sound(), reminders: reminders),
                                         reminders: reminders, uploads: Uploads(store: store) { await Self.token(web).map { "matrix_session=" + $0 } })
            bridge.signedOut = { [weak self] in self?.pageSignedOut() }
            bridge.signedIn = { [weak self] in self?.checkLogin() }
            bridge.todosChanged = { [weak self] in self?.today.changedOnPage() }
            bridge.focusChanged = { [weak self] in self?.today.focusOnPage($0) }
            let info = Bundle.main.infoDictionary ?? [:], version = info["CFBundleShortVersionString"] as? String ?? "", built = info["HDYBuildTime"] as? String ?? ""
            web.configuration.userContentController.add(bridge, name: "haoduoyu")
            shell.scripts = [PageScript.load("app", ["VERSION": version, "BUILT": built]), PageScript.load("recorder")]
            shell.cards = [
                PageCard(slot: "about", id: "version", title: "应用更新", rows: [.init(kind: "text", id: "now", text: "当前版本 \(version)（\(info["CFBundleVersion"] as? String ?? "")）")]
                    + (life.map { [.init(kind: "hint", id: "until", text: $0.line(.now)), .init(kind: "button", id: "testflight", text: "打开 TestFlight")] } ?? [])),
                PageCard(slot: "todo", id: "widgets", title: "小组件和锁屏", rows: [
                    .init(kind: "hint", id: "how", text: "桌面：按住空白处，点左上角“编辑”，再点“添加小组件”，搜“好多鱼”。锁屏：按住锁定屏幕，点“自定”，再点“添加小组件”。")]),
            ]
            recording = bridge
        }
        shell.cardTapped = { [weak self] _, row in if row == "testflight" { self?.openTestFlight() } }
        shell.microphoneDenied = { [weak self] in if AVAudioApplication.shared.recordPermission == .denied { self?.recording?.askForMicrophone() } }
        shell.loaded = { [weak self] in
            self?.loaded = true
            self?.checkLogin()
        }
    }

    func appear() {
        // 小组件上点一下，系统会在后台叫醒 App，那时不用把整个网站打开。
        if !opened {
            opened = true
            shell.open()
        } else {
            shell.comeBack()
            checkLogin()
        }
        recording?.appear()
        Task { await today.refresh() }
        warnBeforeTheEnd()
    }

    // MARK: 这一版还能用多久

    /// 到期打不开时，还没传完的录音也拿不出来，所以要早说。通知留给一直没打开 App 的情形；打开了就当面说，一天最多一次，录音时不说。
    private func warnBeforeTheEnd() {
        guard let life else { return }
        Reminders().beforeTheEnd(life.reminder())
        let today = Beijing.day(.now), key = "warned-expiry"
        guard life.isEnding(.now), !shell.microphoneTaken(), UserDefaults.standard.string(forKey: key) != today else { return }
        UserDefaults.standard.set(today, forKey: key)
        Task {
            let words = "这一版还能用 \(life.daysLeft(.now)) 天，到期后就打不开了。去 TestFlight 里点“更新”，待办、登录和没传完的录音都还在。"
            if await shell.ask(words, field: nil, yes: "打开 TestFlight") != nil { openTestFlight() }
        }
    }

    private func openTestFlight() {
        UIApplication.shared.open(URL(string: "itms-beta://")!) { opened in
            if !opened { UIApplication.shared.open(URL(string: "https://testflight.apple.com/")!) }
        }
    }

    func leave() {
        shell.leave()
        today.leave()
    }

    // MARK: 登录

    private func checkLogin() {
        Task {
            let token = await Self.token(shell.web)
            if token != nil || loaded { await today.bind(token) }
        }
    }

    private func pageSignedOut() {
        shell.putAway()
        Task { await today.signOut() }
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

    // MARK: 从外面进来

    func go(_ route: Route) {
        switch route {
        case .todos, .notes, .focus: shell.show(route.rawValue)
        case .record: recording?.startFromOutside()
        case .add: Task { await addTodo() }
        }
    }

    /// 写的什么就记什么，直接交给网站。没连上才交给网页自己的输入框，它断网也存得下；平时不用它，因为“明天买牛奶”这样的话，它还要人再确认一次，切走就没了。
    private func addTodo(_ draft: String = "", _ title: String = "添加待办") async {
        // 从图标、控制中心冷启动时窗口还没出来，弹早了系统会直接丢掉，一声不响。
        for _ in 0..<100 where shell.topController == nil || UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
        guard let text = await shell.ask(title, field: draft, hint: "待办内容", yes: "添加")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        do {
            try await Today.shared.add(text)
            // 网页听到这个会重新读一遍清单。
            _ = try? await shell.web.evaluateJavaScript("window.dispatchEvent(new Event('focus'))")
            await today.show()
        } catch {
            if await leaveToPage(text) { return }
            // 写好的字不能丢，连同原因再给一次。
            await addTodo(text, (error as? Today.Trouble)?.text ?? "没记上，请再试一次")
        }
    }

    /// 替人填进网页的输入框。返回 false 表示网页没接住。
    private func leaveToPage(_ text: String) async -> Bool {
        guard shell.phase == .ready, text.utf16.count <= 500 else { return false }
        let done = try? await shell.web.callAsyncJavaScript("""
            const wait = async find => { for (let i = 0; i < 50; i++) { const found = find(); if (found) return found; await new Promise(done => setTimeout(done, 100)); } };
            if (!document.querySelector('#todo-form')) document.querySelector('.mobile-nav [data-nav="todos"]')?.click();
            const form = await wait(() => document.querySelector('#todo-form'));
            const field = form?.querySelector('#todo-text');
            if (!field || form.dataset.date !== day || field.value.trim()) return false;
            field.value = text;
            field.dispatchEvent(new Event('input', {bubbles: true}));
            form.requestSubmit();
            return true;
            """, arguments: ["text": text, "day": Beijing.day(.now)], contentWorld: .page) as? Bool
        return done == true
    }

    // MARK: 准备

    private static func sound() -> any SoundSource {
        #if DEBUG
        if let speed = ProcessInfo.processInfo.environment["HDY_FAKE_SOUND"].flatMap(Int.init) { return ToneSource(speed: speed) }
        #endif
        return Microphone()
    }
}
