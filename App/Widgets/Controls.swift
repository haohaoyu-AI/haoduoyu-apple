import AppIntents
import SwiftUI
import WidgetKit

/// 控制中心、锁屏角上和操作按钮能放的两个开关。名字装上以后不能改。
struct RecordControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "xyz.haoduoyu.control.record") {
            ControlWidgetButton(action: RecordIntent()) { Label("录音", systemImage: "mic.fill") }
        }
        .displayName("录音")
        .description("打开好多鱼，马上开始录。")
    }
}

struct AddTodoControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "xyz.haoduoyu.control.add-todo") {
            ControlWidgetButton(action: OpenAddIntent()) { Label("记待办", systemImage: "plus.circle") }
        }
        .displayName("记待办")
        .description("打开好多鱼，记一条今天的待办。")
    }
}
