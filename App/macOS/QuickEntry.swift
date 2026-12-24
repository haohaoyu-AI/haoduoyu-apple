import AppKit

/// 不开窗口记一条待办。按快捷键它就出来，回车记下，Esc 收起。
/// 它是一块浮在最上面的小面板，出来时不把好多鱼整个提到前面，记完人还在原来的应用里。
@MainActor
final class QuickEntry: NSObject, NSTextFieldDelegate {
    private static let hint = "回车记到今天的待办，Esc 收起"

    /// 记下这句话。记上了回答 nil，没记上回答给人看的原因。
    var save: (String) async -> String? = { _ in nil }

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 84),
                                styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: true)
    private let field = NSTextField(string: "")
    private let note = NSTextField(labelWithString: QuickEntry.hint)
    private var saving = false

    override init() {
        super.init()
        panel.title = "记一条待办"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // 在哪个桌面、别的应用是不是全屏，按了都要出得来。
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        field.frame = NSRect(x: 16, y: 40, width: 428, height: 26)
        field.placeholderString = "要做什么？"
        field.font = .systemFont(ofSize: 15)
        field.target = self
        field.action = #selector(submit)
        field.delegate = self
        // 不然面板一收起、焦点一走，也算按了回车。
        field.cell?.sendsActionOnEndEditing = false
        note.frame = NSRect(x: 16, y: 14, width: 428, height: 16)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        panel.contentView?.addSubview(field)
        panel.contentView?.addSubview(note)
    }

    func show() {
        // 没开着才挪位置：屏幕上方三分之一处，人挪过就留在挪到的地方。
        if !panel.isVisible, let screen = NSScreen.main {
            let area = screen.visibleFrame, size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.minY + area.height * 0.62))
        }
        if !saving { say(Self.hint, bad: false) }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.makeFirstResponder(field)
    }

    /// 测试时替人打字。
    func fill(_ text: String) { field.stringValue = text }

    /// 按了回车。输入法选字时的回车到不了这里。
    @objc private func submit() {
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saving, !text.isEmpty else { return }
        Task { await send(text) }
    }

    /// 记下去。记上了收起面板；没记上，字留着，原因写在下面。
    @discardableResult
    func send(_ text: String) async -> String? {
        saving = true
        field.isEnabled = false
        say("正在记…", bad: false)
        let trouble = await save(text)
        saving = false
        field.isEnabled = true
        if let trouble {
            say(trouble, bad: true)
            panel.makeFirstResponder(field)
        } else {
            field.stringValue = ""
            panel.orderOut(nil)
        }
        return trouble
    }

    private func say(_ text: String, bad: Bool) {
        note.stringValue = text
        note.textColor = bad ? .systemRed : .secondaryLabelColor
    }

    /// Esc：收起面板，写了一半的字留着，下次出来还在。
    nonisolated func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        MainActor.assumeIsolated { panel.orderOut(nil) }
        return true
    }
}
