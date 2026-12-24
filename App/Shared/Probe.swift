#if DEBUG
import Foundation
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 只编进测试版，正式版里没有。云端测试用它在网页里填假账号登录、点按钮，并把看到的页面状态写进文件。
@MainActor
enum Probe {
    private static let read = """
    const registration = 'serviceWorker' in navigator ? await navigator.serviceWorker.getRegistration() : null;
    return {
      href: location.href,
      login: Boolean(document.querySelector('#login-form')),
      workspace: Boolean(document.querySelector('.shell[data-user] #main')),
      todos: (document.querySelector('#todo-items')?.innerText || '').trim().slice(0, 2000),
      message: document.querySelector('.form-message')?.textContent || '',
      serviceWorkerAvailable: 'serviceWorker' in navigator,
      serviceWorkerActive: Boolean(registration?.active),
      controlled: 'serviceWorker' in navigator && Boolean(navigator.serviceWorker.controller),
      caches: 'caches' in window ? (await caches.keys()).length : -1,
      width: innerWidth,
      height: innerHeight,
      agent: navigator.userAgent
    };
    """

    private static let signIn = """
    const form = document.querySelector('#login-form');
    if (!form) return false;
    for (const [name, value] of [['username', user], ['password', password]]) {
      const field = form.elements[name];
      field.value = value;
      field.dispatchEvent(new Event('input', {bubbles: true}));
    }
    form.requestSubmit();
    return true;
    """

    /// 最近一次读到的网页状态。网页弹着确认框时整个停住，读它会一直等，所以读网页和写状态分开。
    @MainActor
    private final class Seen {
        var page: [String: Any] = [:]
        var reading = false
        var submitted = false
        var todosAfter = -1
    }

    /// Mac 版自己的状态（窗口、菜单栏、录音），和可以替人点的东西。由 Mac 的入口接上，iPhone 上是空的。
    static var more: () -> [String: Any] = { [:] }
    static var press: (String, String) async -> Any? = { _, _ in nil }

    static func run(_ shell: WebShell) async {
        let environment = ProcessInfo.processInfo.environment
        guard let name = environment["HDY_PROBE"] else { return }
        let folder = environment["HDY_PROBE_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.documentsDirectory.appending(path: "probe", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clock = ContinuousClock(), start = clock.now, seen = Seen()
        func elapsed() -> Int { Int((clock.now - start) / Duration.milliseconds(1)) }
        // 测试脚本把要做的事写进 ask.json，做完的结果写进 answer.json，靠编号对上。
        let question = folder.appending(path: "ask.json")
        var answered = asked(in: question)?.id ?? 0
        while !Task.isCancelled {
            if !seen.reading {
                seen.reading = true
                Task {
                    seen.page = await look(shell, seen, environment["HDY_TEST_USER"], environment["HDY_TEST_PASSWORD"])
                    if seen.todosAfter < 0, let todos = seen.page["todos"] as? String, !todos.isEmpty { seen.todosAfter = elapsed() }
                    seen.reading = false
                }
            }
            var state: [String: Any] = ["phase": "\(shell.phase)", "problem": shell.problem, "view": shell.view, "question": shell.question?.message ?? "",
                                        "sheet": sheetOpen(shell), "submitted": seen.submitted, "elapsed": elapsed(), "todosAfter": seen.todosAfter]
            state.merge(seen.page) { native, _ in native }
            state.merge(more()) { native, _ in native }
            #if os(iOS)
            // 有系统弹框盖着时 App 到不了前台，网页也就不去打开。记下来，走查等不到网页时能说清是不是这个原因。
            state["front"] = UIApplication.shared.applicationState == .active
            #endif
            write(state, folder.appending(path: name + ".json"))
            if let ask = asked(in: question), ask.id != answered {
                answered = ask.id
                Task { write(await answer(ask, shell), folder.appending(path: "answer.json")) }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private static func look(_ shell: WebShell, _ seen: Seen, _ user: String?, _ password: String?) async -> [String: Any] {
        do {
            let page = try await shell.web.callAsyncJavaScript(read, contentWorld: .page) as? [String: Any] ?? [:]
            if !seen.submitted, page["login"] as? Bool == true, let user, let password {
                let sent = try await shell.web.callAsyncJavaScript(signIn, arguments: ["user": user, "password": password], contentWorld: .page)
                seen.submitted = sent as? Bool ?? false
            }
            return page
        } catch { return ["error": String(describing: error)] }
    }

    private static func answer(_ ask: Ask, _ shell: WebShell) async -> [String: Any] {
        var answer: [String: Any] = ["id": ask.id]
        switch ask.native {
        // 替人点原生的东西：弹框上的按钮、返回、收起面板。
        case "yes": shell.question?.answer(ask.code)
        case "no": shell.question?.answer(nil)
        case "back": shell.goBack()
        case "away": shell.putAway()
        // 别的名字是 Mac 版自己的：菜单栏、关窗口、录音。code 里是要用的字。
        case let name?: answer["value"] = await press(name, ask.code) ?? NSNull()
        case nil:
            do { answer["value"] = try await shell.web.callAsyncJavaScript(ask.code, contentWorld: .page) ?? NSNull() }
            catch { answer["error"] = String(describing: error) }
        }
        return answer
    }

    private static func write(_ value: [String: Any], _ file: URL) {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) { try? data.write(to: file, options: .atomic) }
    }

    private struct Ask: Decodable {
        let id: Int
        let code: String
        var native: String?
    }

    private static func sheetOpen(_ shell: WebShell) -> Bool {
        #if os(iOS)
        return shell.topController is UIActivityViewController
        #else
        return false
        #endif
    }

    private static func asked(in file: URL) -> Ask? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Ask.self, from: $0) }
    }

    #if os(macOS)
    /// 云端的 Mac 没有麦克风。让网页引擎换成它自带的合成声音，网页自己的录音机才开得起来。
    /// 用的是引擎没公开的开关，所以只在测试版里、测试脚本要求时才碰。
    static func fakeMicrophone(_ configuration: WKWebViewConfiguration) {
        guard ProcessInfo.processInfo.environment["HDY_FAKE_SOUND"] != nil else { return }
        typealias Switch = @convention(c) (AnyObject, Selector, Bool) -> Void
        let preferences = configuration.preferences
        for (name, on) in [("_setMockCaptureDevicesEnabled:", true), ("_setMediaCaptureRequiresSecureConnection:", false)] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(type(of: preferences), selector) else { continue }
            unsafeBitCast(method_getImplementation(method), to: Switch.self)(preferences, selector, on)
        }
    }

    /// Mac 上从 App 里截网页，不用另外给截屏权限。
    static func picture(_ shell: WebShell) async {
        let environment = ProcessInfo.processInfo.environment
        guard let name = environment["HDY_PROBE"], let folder = environment["HDY_PROBE_DIR"] else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            guard let image = try? await shell.web.takeSnapshot(configuration: nil),
                  let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
            try? png.write(to: URL(filePath: folder).appending(path: name + "-page.png"), options: .atomic)
        }
    }
    #endif
}
#endif
