import AppKit
import AVFoundation
import SwiftUI
import WebKit

/// Mac 版的各部分在这里接到一起：窗口、菜单栏上的鱼、全局快捷键、今天的待办、录音。
/// 界面还是网站。这里只做网站做不到的：关了窗口 App 还在，不开窗口就能记一条，录着音时电脑不打瞌睡。
@main
@MainActor
final class MacApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    /// 系统不替我们拿着它，自己拿着。
    private static let shared = MacApp()

    static func main() {
        let app = NSApplication.shared
        app.delegate = shared
        app.setActivationPolicy(.regular)
        app.run()
    }

    let shell = WebShell()
    private(set) lazy var recorder = PageRecorder(shell: shell)
    private lazy var login = LoginWatch(web: shell.web)
    private lazy var status = StatusMenu(app: self)
    private lazy var quick = QuickEntry()
    private lazy var window = makeWindow()

    // MARK: 开和关

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        shell.loaded = { [weak self] in self?.login.pageLoaded() }
        shell.microphoneDenied = { [weak self] in self?.microphoneDenied() }
        login.changed = { [weak self] in self?.status.reload() }
        recorder.changed = { [weak self] in self?.status.showRecording() }
        quick.save = { [weak self] text in await self?.add(text) }
        status.install()
        HotKeys.shared.pressed = { [weak self] key in self?.pressed(key) }
        HotKeys.shared.turn(on: !UserDefaults.standard.bool(forKey: HotKeys.offKey))
        showWindow()
        shell.open()
        #if DEBUG
        startProbe()
        #endif
    }

    /// 关掉窗口不退出：菜单栏上的鱼还在，录着的音接着录。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 点程序坞上的图标：窗口收起来了就再拿出来。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWindow() }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// 录着音时不让退出：网页还没来得及把最后一截存好，一退就丢了。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recorder.isCapturing else { return .terminateNow }
        showWindow()
        Task { await shell.tell("正在录音。先点“完成”，等录音存好了再退出。") }
        return .terminateCancel
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        let page = NSHostingView(rootView: ShellView(shell: shell))
        // 窗口多大由人定，不跟着里面的内容变。
        page.sizingOptions = []
        window.title = "好多鱼"
        window.contentView = page
        window.contentMinSize = NSSize(width: 480, height: 560)
        // 关窗口只是收起来，窗口和里面的网页都留着：网页被拿出窗口的话，它自己的录音机可能就停了。
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        // 记住上次摆在哪里、多大。
        _ = window.setFrameAutosaveName("main")
        window.delegate = self
        return window
    }

    func showWindow() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // 从快捷键、菜单栏过来时，系统不一定肯把整个 App 提到最前，窗口自己先出来。
        window.orderFrontRegardless()
    }

    /// 菜单里的“打开好多鱼窗口”。
    @objc func openMain(_ sender: Any?) { showWindow() }

    // MARK: 快捷键

    private func pressed(_ key: HotKeys.Key) {
        switch key {
        case .note: quick.show()
        case .record: Task { await toggleRecording() }
        }
    }

    func showQuickEntry() { quick.show() }

    // MARK: 待办

    /// 不开窗口记一条。记上了回答 nil，没记上回答给人看的原因。
    private func add(_ text: String) async -> String? {
        // 刚打开就按了快捷键：登录可能还没核对过，先核对。
        await login.settle()
        do {
            try await Today.shared.add(text)
        } catch {
            // Today 里的话是写给手机的。
            return ((error as? Today.Trouble)?.text ?? "没记上，请再试一次").replacingOccurrences(of: "手机", with: "电脑")
        }
        refreshPage()
        status.reload()
        return nil
    }

    /// 刚在菜单栏里勾了、记了：网页听到这个会核对一遍，把清单换成新的。窗口收着时它不动，等窗口出来自己会核对。
    func refreshPage() {
        guard shell.phase == .ready else { return }
        shell.web.evaluateJavaScript("window.dispatchEvent(new Event('focus'))")
    }

    // MARK: 录音

    /// 没在录就开始，在录就完成。两样都先把窗口拿出来：网页开麦克风要窗口在眼前；录完它要问存成日记还是长录音。
    @discardableResult
    func toggleRecording() async -> Bool {
        showWindow()
        if await recorder.look().recording { return await recorder.finish() }
        return await recorder.start()
    }

    /// 网页要用麦克风，系统不给：带人去系统设置里打开。
    private func microphoneDenied() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .denied else { return }
        showWindow()
        Task {
            guard await shell.ask("好多鱼还不能用麦克风。请在“系统设置 › 隐私与安全性 › 麦克风”里打开好多鱼。", field: nil, yes: "打开系统设置") != nil,
                  let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
            NSWorkspace.shared.open(settings)
        }
    }

    // MARK: 云端测试

    #if DEBUG
    /// 只编进测试版。把窗口、菜单栏、录音现在的样子交给探针，并替人点菜单、关窗口。
    private func startProbe() {
        Probe.more = { [weak self] in self?.seen() ?? [:] }
        Probe.press = { [weak self] name, text in await self?.press(name, text) }
        Task { await Probe.run(shell) }
        Task { await Probe.picture(shell) }
    }

    private func seen() -> [String: Any] {
        let face = recorder.face, capture = shell.web.microphoneCaptureState
        return ["window": window.isVisible, "bar": status.barTitle, "hotkeys": HotKeys.shared.summary,
                "capture": capture == .active ? "active" : capture == .muted ? "muted" : "none",
                "recording": face.recording, "clock": face.time, "recordStatus": face.status]
    }

    private func press(_ name: String, _ text: String) async -> Any? {
        switch name {
        case "menu":
            await status.refresh()
            return status.titles
        case "tick": return await status.tick(text: text)
        case "add":
            quick.show()
            quick.fill(text)
            if let trouble = await quick.send(text) { return trouble }
            return true
        case "close":
            window.performClose(nil)
            return true
        case "open":
            showWindow()
            return true
        case "record": return await toggleRecording()
        default: return nil
        }
    }
    #endif
}
