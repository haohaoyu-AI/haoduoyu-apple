#if DEBUG
import Foundation
import WebKit
#if os(macOS)
import AppKit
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

    static func run(_ shell: WebShell) async {
        let environment = ProcessInfo.processInfo.environment
        guard let name = environment["HDY_PROBE"] else { return }
        let folder = environment["HDY_PROBE_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.documentsDirectory.appending(path: "probe", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clock = ContinuousClock()
        let start = clock.now
        var submitted = false
        var todosAfter: Int?
        // 测试脚本把要在网页里做的事写进 ask.json，做完的结果写进 answer.json，靠编号对上。
        let question = folder.appending(path: "ask.json")
        var answered = asked(in: question)?.id ?? 0
        while !Task.isCancelled {
            var state: [String: Any] = ["phase": "\(shell.phase)", "problem": shell.problem]
            do {
                let page = try await shell.web.callAsyncJavaScript(read, contentWorld: .page)
                if let page = page as? [String: Any] { state.merge(page) { $1 } }
                if !submitted, state["login"] as? Bool == true,
                   let user = environment["HDY_TEST_USER"], let password = environment["HDY_TEST_PASSWORD"] {
                    let sent = try await shell.web.callAsyncJavaScript(
                        signIn, arguments: ["user": user, "password": password], contentWorld: .page)
                    submitted = sent as? Bool ?? false
                }
            } catch {
                state["error"] = String(describing: error)
            }
            let sinceStart: Duration = clock.now - start
            let elapsed = Int(sinceStart / Duration.milliseconds(1))
            if todosAfter == nil, let todos = state["todos"] as? String, !todos.isEmpty { todosAfter = elapsed }
            state["submitted"] = submitted
            state["elapsed"] = elapsed
            state["todosAfter"] = todosAfter ?? -1
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) {
                try? data.write(to: folder.appending(path: name + ".json"), options: .atomic)
            }
            if let ask = asked(in: question), ask.id != answered {
                answered = ask.id
                var answer: [String: Any] = ["id": ask.id]
                do { answer["value"] = try await shell.web.callAsyncJavaScript(ask.code, contentWorld: .page) ?? NSNull() }
                catch { answer["error"] = String(describing: error) }
                if let data = try? JSONSerialization.data(withJSONObject: answer) {
                    try? data.write(to: folder.appending(path: "answer.json"), options: .atomic)
                }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private struct Ask: Decodable {
        let id: Int
        let code: String
    }

    private static func asked(in file: URL) -> Ask? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Ask.self, from: $0) }
    }

    #if os(macOS)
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
