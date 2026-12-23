import SwiftUI
import WidgetKit

@main
struct HaoduoyuWidgets: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        FocusLive()
        RecordingLive()
        RecordControl()
        AddTodoControl()
    }
}
