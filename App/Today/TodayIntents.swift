import AppIntents
import WidgetKit

/// 小组件上的圆圈。就在小组件的进程里办，不用打开 App。
struct CompleteTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "勾选待办"
    static let isDiscoverable = false

    @Parameter(title: "编号") var todo: String
    @Parameter(title: "版本") var version: Int
    @Parameter(title: "日期") var day: String
    @Parameter(title: "登录次序") var epoch: Int

    init() {}

    init(_ row: TodayContent.Row, day: String, epoch: Int) {
        todo = row.id
        version = row.version
        self.day = day
        self.epoch = epoch
    }

    func perform() async throws -> some IntentResult {
        await Today.shared.complete(todo, version: version, day: day, epoch: epoch)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// 开始、暂停、继续、结束专注。系统会在 App 的进程里跑它：只有 App 能更新锁屏计时、安排到点提醒。
struct FocusIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "专注计时"
    static let isDiscoverable = false

    @Parameter(title: "操作") var action: String
    @Parameter(title: "编号") var session: String
    @Parameter(title: "版本") var version: Int
    @Parameter(title: "登录次序") var epoch: Int

    init() {}

    init(_ action: Today.FocusAction, _ session: FocusSession? = nil, epoch: Int) {
        self.action = action.rawValue
        self.session = session?.id ?? ""
        version = session?.version ?? 0
        self.epoch = epoch
    }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        if let action = Today.FocusAction(rawValue: action) {
            await TodaySurface.shared.focus(action, session: session, version: version, epoch: epoch)
        }
        #endif
        return .result()
    }
}

/// 编辑小组件时可以只看一个标签。
struct ChooseTagIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "今日待办"
    static let description = IntentDescription("选择只看哪个标签。")

    @Parameter(title: "标签", optionsProvider: Tags()) var tag: String?

    struct Tags: DynamicOptionsProvider {
        func results() async throws -> [String] {
            // “全部”总要在：网站上关掉了它，也得能改回来。
            [TodayCard.all] + (await Today.shared.state.content?.tags ?? []).filter { $0 != TodayCard.all }
        }

        func defaultResult() async -> String? { TodayCard.all }
    }
}

/// 打开 App 马上开始录。控制中心、锁屏角上、操作按钮和快捷指令都用它。
struct RecordIntent: AppIntent {
    static let title: LocalizedStringResource = "录音"
    static let description = IntentDescription("打开好多鱼，马上开始录。")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        PhoneApp.shared.go(.record)
        #endif
        return .result()
    }
}

/// 打开 App，弹出记待办的输入框。
struct OpenAddIntent: AppIntent {
    static let title: LocalizedStringResource = "打开记待办"
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        PhoneApp.shared.go(.add)
        #endif
        return .result()
    }
}
