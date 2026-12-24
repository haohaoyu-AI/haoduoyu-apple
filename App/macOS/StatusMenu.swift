import AppKit

/// 菜单栏上的那条鱼。点开是今天的待办：勾一条、记一条、开始和结束录音，都不用打开窗口。
/// 待办用的是和 iPhone 小组件同一套规矩（Core/Today）：算数的始终是网站，这里只是一份副本。
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    /// 菜单里最多列几条待办，再多就请人打开窗口看。
    private static let most = 8

    private unowned let app: MacApp
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var state = Today.State.signedOut
    /// 菜单正开着。
    private var open = false
    /// 菜单里写着录音时间的那一行。开着菜单时每秒只换它的字，整个重画的话，鼠标停着的那一行会跳。
    private var clockRow: NSMenuItem?
    private var shownRecording = false
    /// 图标旁边平时的字。有图标时是空的。
    private var plain = ""

    init(app: MacApp) {
        self.app = app
        super.init()
    }

    func install() {
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "fish", accessibilityDescription: "好多鱼")
            button.imagePosition = .imageLeading
            // 录音时间每秒在变，用等宽的数字，旁边的图标才不会跟着晃。
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.toolTip = "好多鱼"
            // 万一系统里没有这个图标，写个字顶上，不能什么都没有。
            if button.image == nil { plain = "鱼" }
        }
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        showRecording()
        rebuild()
    }

    // MARK: 给测试看的

    /// 菜单栏上图标旁边的字。
    var barTitle: String { item.button?.title ?? "" }

    /// 菜单里现在的每一行。
    var titles: [String] {
        rebuild()
        return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }

    // MARK: 内容从哪来

    /// 登录变了，或者刚在别处勾了、记了：照手上那份重画。
    func reload() { Task { await take() } }

    /// 问网站要一份新的。二十秒内刚问过就不再问。
    func refresh() async {
        await Today.shared.refresh(ifOlderThan: 20)
        await take()
    }

    private func take() async {
        let now = await Today.shared.state
        guard now != state else { return }
        state = now
        if open { rebuild() }
    }

    // 这两个由系统来叫。写成 nonisolated 再转回主线程，系统的声明怎么标都编得过。
    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated { rebuild() }
    }

    nonisolated func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            open = true
            // 先照手上的画，同时去问一份新的，回来了当场换。
            Task { await refresh() }
            Task { _ = await app.recorder.look() }
        }
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        MainActor.assumeIsolated { open = false }
    }

    // MARK: 画

    private func rebuild() {
        menu.removeAllItems()
        clockRow = nil
        todoRows()
        menu.addItem(.separator())
        let keys = HotKeys.shared
        add("记一条待办…", #selector(quickAdd), key: keys.isOn(.note) ? "n" : "")
        let face = app.recorder.face
        shownRecording = face.recording
        if face.recording {
            clockRow = add(Self.clockLine(face), nil)
            add("完成录音", #selector(record), key: keys.isOn(.record) ? "r" : "")
        } else {
            add("开始录音", #selector(record), key: keys.isOn(.record) ? "r" : "")
        }
        menu.addItem(.separator())
        add("打开好多鱼", #selector(openApp))
        add("全局快捷键", #selector(toggleKeys)).state = keys.on ? .on : .off
        if !keys.taken.isEmpty { add("有快捷键被别的应用占着，按了没用", nil) }
        menu.addItem(.separator())
        let quit = add("退出好多鱼", #selector(quit))
        quit.keyEquivalent = "q"
    }

    private func todoRows() {
        guard let content = state.content else {
            add("登录好多鱼以后，这里是今天的待办", #selector(openApp))
            return
        }
        // Today 里的话是写给手机的。
        if let notice = content.notice, notice.until > .now { add(notice.text.replacingOccurrences(of: "App", with: "好多鱼"), nil) }
        guard content.updatedAt != nil else {
            add(content.failedAt == nil ? "正在读今天的待办…" : "没连上，待办还没读到", nil)
            return
        }
        let rows = content.rows
        add((rows.isEmpty ? "今天的待办都做完了" : "今天还有 \(rows.count) 条待办") + (content.failedAt == nil ? "" : "（没连上，可能不是最新的）"), nil)
        for row in rows.prefix(Self.most) {
            let line = add(Self.short(row.text) + (row.tally.isEmpty ? "" : "　" + row.tally), #selector(tick(_:)))
            line.representedObject = row.id
            line.image = NSImage(systemSymbolName: "circle", accessibilityDescription: "勾掉")
            line.toolTip = "点一下勾掉：" + row.text
        }
        if rows.count > Self.most { add("还有 \(rows.count - Self.most) 条，打开好多鱼看", #selector(openApp)) }
    }

    /// action 是 nil 的只是一行字，点不了。key 是快捷键里的那个字母，前面是 Control 和 Option。
    @discardableResult
    private func add(_ title: String, _ action: Selector?, key: String = "") -> NSMenuItem {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: key)
        row.target = self
        row.isEnabled = action != nil
        if !key.isEmpty { row.keyEquivalentModifierMask = [.control, .option] }
        menu.addItem(row)
        return row
    }

    /// 菜单太宽不好看，长的待办截短，完整的在悬停提示里。
    private static func short(_ text: String) -> String {
        let line = text.replacingOccurrences(of: "\n", with: " ")
        return line.count > 28 ? String(line.prefix(27)) + "…" : line
    }

    private static func clockLine(_ face: PageRecorder.Face) -> String {
        (face.status.isEmpty ? "正在录音" : face.status) + " " + face.time
    }

    /// 录音开始、结束，或者时间走了一秒。
    func showRecording() {
        let face = app.recorder.face
        item.button?.title = face.recording ? plain + " " + face.time : plain
        item.button?.contentTintColor = face.recording ? .systemRed : nil
        guard open else { return }
        if face.recording == shownRecording, face.recording { clockRow?.title = Self.clockLine(face) } else if face.recording != shownRecording { rebuild() }
    }

    // MARK: 点

    @objc private func tick(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Task { await complete(id) }
    }

    /// 勾掉一条。勾没勾上，Today 会留一句话，下次打开菜单看得见。
    private func complete(_ id: String) async {
        guard case .ready(let content, let epoch) = state, let row = content.rows.first(where: { $0.id == id }) else { return }
        await Today.shared.complete(row.id, version: row.version, day: content.day, epoch: epoch)
        app.refreshPage()
        await take()
    }

    /// 测试时替人点：按文字找到那一条，勾掉。没找到回答 false。
    func tick(text: String) async -> Bool {
        guard let row = state.content?.rows.first(where: { $0.text == text }) else { return false }
        await complete(row.id)
        return true
    }

    @objc private func quickAdd() { app.showQuickEntry() }

    @objc private func record() { Task { await app.toggleRecording() } }

    @objc private func openApp() { app.showWindow() }

    @objc private func toggleKeys() {
        let keys = HotKeys.shared
        keys.turn(on: !keys.on)
        UserDefaults.standard.set(!keys.on, forKey: HotKeys.offKey)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
