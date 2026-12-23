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
    private var opened = false
    /// 网页至少完整打开过一次。在那之前读不到登录，不等于没登录。
    private var loaded = false

    private init() {
        let web = shell.web, page = web.configuration.userContentController
        // 存不了录音时不接录音，网站仍然能用它自己的录法。
        if let store = try? TakeStore(root: URL.applicationSupportDirectory.appending(path: "Recordings", directoryHint: .isDirectory)) {
            let reminders = Reminders()
            let bridge = RecordingBridge(shell: shell, store: store, recorder: Recorder(store: store, source: Self.sound(), reminders: reminders),
                                         reminders: reminders, uploads: Uploads(store: store) { await Self.token(web).map { "matrix_session=" + $0 } })
            bridge.signedOut = { [weak self] in self?.pageSignedOut() }
            bridge.signedIn = { [weak self] in self?.checkLogin() }
            bridge.todosChanged = { [weak self] in self?.today.changedOnPage() }
            page.add(bridge, name: "haoduoyu")
            page.addUserScript(WKUserScript(source: Self.script("app"), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            page.addUserScript(WKUserScript(source: Self.script("recorder"), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            recording = bridge
        }
        shell.loaded = { [weak self] in
            self?.loaded = true
            self?.checkLogin()
            self?.recording?.pageLoaded()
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
    }

    func leave() { today.leave() }

    // MARK: 登录

    private func checkLogin() {
        Task {
            let token = await Self.token(shell.web)
            if token != nil || loaded { await today.bind(token) }
        }
    }

    private func pageSignedOut() { Task { await today.signOut() } }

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

    /// 先用网页自己的输入框记：断网也能存下，还认得“明天买牛奶”。网页没准备好，再直接交给网站。
    private func addTodo(_ draft: String = "", _ title: String = "添加待办") async {
        guard let text = await shell.ask(title, field: draft, hint: "待办内容", yes: "添加")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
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
        guard done != true else { return }
        do {
            try await Today.shared.add(text)
            _ = try? await shell.web.evaluateJavaScript("window.dispatchEvent(new Event('focus'))")
            await today.refresh()
        } catch {
            // 写好的字不能丢，连同原因再给一次。
            await addTodo(text, (error as? Today.Trouble)?.text ?? "没记上，请再试一次")
        }
    }

    // MARK: 准备

    private static func sound() -> any SoundSource {
        #if DEBUG
        if let speed = ProcessInfo.processInfo.environment["HDY_FAKE_SOUND"].flatMap(Int.init) { return ToneSource(speed: speed) }
        #endif
        return Microphone()
    }

    /// 读随 App 带着的页面脚本，把版本和网站地址填进去。
    private static func script(_ name: String) -> String {
        guard let file = Bundle.main.url(forResource: name, withExtension: "js"), var text = try? String(contentsOf: file, encoding: .utf8) else {
            assertionFailure("缺少 \(name).js")
            return ""
        }
        let info = Bundle.main.infoDictionary ?? [:]
        let facts = ["ORIGIN": SiteClient(origin: Site.origin.absoluteString).origin, "VERSION": info["CFBundleShortVersionString"] as? String ?? "",
                     "BUILT": info["HDYBuildTime"] as? String ?? ""]
        for (key, value) in facts {
            let quoted = (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
            text = text.replacingOccurrences(of: "{\(key)}", with: quoted)
        }
        return text
    }
}
