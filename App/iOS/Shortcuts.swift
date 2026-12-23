import AppIntents
import WidgetKit

/// 快捷指令和 Siri 里的“记待办”。问一句内容就记下，不用打开 App。
struct AddTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "记待办"
    static let description = IntentDescription("记一条今天的待办，不用打开 App。")

    @Parameter(title: "内容", requestValueDialog: "要记什么？") var text: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        do { try await Today.shared.add(text) } catch { throw Said(text: (error as? Today.Trouble)?.text ?? "没记上，请再试一次") }
        WidgetCenter.shared.reloadAllTimelines()
        return .result(dialog: "已添加")
    }

    /// 系统会把这句话念出来、写出来。
    struct Said: Error, CustomLocalizedStringResourceConvertible {
        let text: String
        var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: text) }
    }
}

struct HaoduoyuShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RecordIntent(), phrases: ["用\(.applicationName)录音", "\(.applicationName)开始录音"], shortTitle: "录音", systemImageName: "mic.fill")
        AppShortcut(intent: AddTodoIntent(), phrases: ["用\(.applicationName)记待办", "\(.applicationName)记一条待办"], shortTitle: "记待办", systemImageName: "plus.circle")
    }
}
