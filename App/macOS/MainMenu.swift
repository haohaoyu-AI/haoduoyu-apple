import AppKit

/// 屏幕顶上那一排菜单。没有它，复制、粘贴、撤销这些快捷键在网页里都不管用。
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let bar = NSMenu()
        // 第一个是 App 自己的菜单，名字系统会换成 App 的名字。
        bar.addItem(menu("好多鱼", [
            item("关于好多鱼", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("隐藏好多鱼", #selector(NSApplication.hide(_:)), "h"),
            item("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("全部显示", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("退出好多鱼", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        // 这些都不指定交给谁，系统会交给正在用的那一个：网页，或者输入框。
        bar.addItem(menu("编辑", [
            item("撤销", Selector(("undo:")), "z"),
            item("重做", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("剪切", #selector(NSText.cut(_:)), "x"),
            item("拷贝", #selector(NSText.copy(_:)), "c"),
            item("粘贴", #selector(NSText.paste(_:)), "v"),
            item("粘贴并匹配样式", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
            item("删除", #selector(NSText.delete(_:))),
            item("全选", #selector(NSText.selectAll(_:)), "a"),
        ]))
        let windows = menu("窗口", [
            item("最小化", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("缩放", #selector(NSWindow.performZoom(_:))),
            item("进入或退出全屏", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            item("关闭窗口", #selector(NSWindow.performClose(_:)), "w"),
            .separator(),
            // 窗口关掉以后，从这里、程序坞或菜单栏的鱼再打开。
            item("打开好多鱼窗口", #selector(MacApp.openMain(_:)), "0"),
        ])
        bar.addItem(windows)
        NSApp.windowsMenu = windows.submenu
        return bar
    }

    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: ""), menu = NSMenu(title: title)
        for item in items { menu.addItem(item) }
        holder.submenu = menu
        return holder
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "", _ keys: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = keys
        return item
    }
}
