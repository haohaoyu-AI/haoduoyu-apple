import SwiftUI
import WebKit

@main
struct HaoduoyuApp: App {
    @State private var phone = PhoneApp()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup { ShellView(shell: phone.shell) }
            .onChange(of: scenePhase) { _, now in
                if now == .active { phone.appear() }
            }
    }
}

/// iPhone 版的各部分在这里接到一起：网页、录音、上传。
@MainActor
final class PhoneApp {
    let shell = WebShell()
    private var recording: RecordingBridge?

    init() {
        let web = shell.web, page = web.configuration.userContentController
        // 存不了录音时不接录音，网站仍然能用它自己的录法。
        if let store = try? TakeStore(root: URL.applicationSupportDirectory.appending(path: "Recordings", directoryHint: .isDirectory)) {
            let reminders = Reminders()
            let bridge = RecordingBridge(shell: shell, store: store, recorder: Recorder(store: store, source: Self.sound(), reminders: reminders),
                                         reminders: reminders, uploads: Uploads(store: store) { await Self.login(web) })
            page.add(bridge, name: "haoduoyu")
            page.addUserScript(WKUserScript(source: Self.script("app"), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            page.addUserScript(WKUserScript(source: Self.script("recorder"), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            recording = bridge
        }
        shell.open()
    }

    func appear() { recording?.appear() }

    private static func sound() -> any SoundSource {
        #if DEBUG
        if let speed = ProcessInfo.processInfo.environment["HDY_FAKE_SOUND"].flatMap(Int.init) { return ToneSource(speed: speed) }
        #endif
        return Microphone()
    }

    /// 网页登录用的那一个 cookie。只取这一个，值不像样的不要。
    private static func login(_ web: WKWebView) async -> String? {
        let host = Site.origin.host() ?? ""
        let found = await web.configuration.websiteDataStore.httpCookieStore.allCookies().first {
            $0.name == "matrix_session" && ($0.domain == host || $0.domain == "." + host)
        }
        guard let value = found?.value, value.wholeMatch(of: /[0-9a-f]{64}/) != nil else { return nil }
        return "matrix_session=" + value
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
