import AppKit
import Carbon

/// 我们登记的快捷键都带这个记号，别人的不认。
private let hotKeyMark: OSType = 0x4844_594B // “HDYK”

/// 系统在主线程上叫它。它不能捎带任何东西，所以只认编号，再转给下面那个类。
private func hotKeyPressed(_ call: EventHandlerCallRef?, _ event: EventRef?, _ data: UnsafeMutableRawPointer?) -> OSStatus {
    var id = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                   MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr, id.signature == hotKeyMark else { return OSStatus(eventNotHandledErr) }
    let number = id.id
    MainActor.assumeIsolated { HotKeys.shared.heard(number) }
    return noErr
}

/// 全局快捷键：好多鱼不在前面、窗口关着时也管用。
/// 用的是系统的老接口 RegisterEventHotKey，不用另外给“辅助功能”权限，也看不到别的按键。
@MainActor
final class HotKeys {
    /// Control + Option 加一个字母。不用空格：系统拿 Control + Option + 空格切输入法。
    enum Key: UInt32, CaseIterable {
        /// N：记一条待办。
        case note = 1
        /// R：开始或完成录音。
        case record

        var code: Int { self == .note ? kVK_ANSI_N : kVK_ANSI_R }
        var name: String { self == .note ? "⌃⌥N" : "⌃⌥R" }
    }

    static let shared = HotKeys()
    /// 人在菜单里关掉了快捷键，记在这个名字下。
    static let offKey = "hotkeys-off"

    var pressed: (Key) -> Void = { _ in }
    private(set) var on = false
    /// 没登记上的，多半被别的应用占着。
    private(set) var taken: Set<Key> = []
    private var held: [Key: EventHotKeyRef] = [:]
    private var listening = false

    func isOn(_ key: Key) -> Bool { held[key] != nil }

    /// 给测试看的一句话。
    var summary: String {
        on ? (taken.isEmpty ? "on" : "taken " + taken.map(\.name).sorted().joined(separator: " ")) : "off"
    }

    func turn(on wanted: Bool) {
        on = wanted
        for ref in held.values { _ = UnregisterEventHotKey(ref) }
        held = [:]
        taken = []
        guard wanted else { return }
        listen()
        for key in Key.allCases {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key.code), UInt32(controlKey | optionKey), EventHotKeyID(signature: hotKeyMark, id: key.rawValue),
                                             GetEventDispatcherTarget(), 0, &ref)
            if status == noErr, let ref { held[key] = ref } else { taken.insert(key) }
        }
    }

    private func listen() {
        guard !listening else { return }
        listening = true
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        _ = InstallEventHandler(GetEventDispatcherTarget(), hotKeyPressed, 1, &kind, nil, nil)
    }

    fileprivate func heard(_ number: UInt32) {
        if let key = Key(rawValue: number) { pressed(key) }
    }
}
