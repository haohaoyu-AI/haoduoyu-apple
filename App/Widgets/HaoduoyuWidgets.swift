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

/// 沿用安卓小组件的颜色。
enum Paint {
    static let surface = pair(0xFDFCFB, 0x292625)
    static let text = pair(0x272625, 0xF3F1EF)
    static let quiet = pair(0x62605E, 0xBBB8B5)
    static let accent = pair(0xA44E38, 0xEFAA93)
    static let band = pair(0xF1EFE8, 0x3A3734)
    static let bandText = pair(0x393531, 0xF3F1EF)
    static let ink = pair(0x2B2A27, 0x2B2A27)
    static let glow = pair(0xFFB789, 0xFFB789)

    private static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
    }

    nonisolated private static func color(_ hex: Int) -> UIColor {
        UIColor(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
    }
}

/// 系统自己走字的钟，不用我们每秒更新。定时的倒着数，不限时的往上数。
struct FocusClock: View {
    let session: FocusSession

    var body: some View {
        if let end = session.end { Text(timerInterval: session.start...end, countsDown: true).monospacedDigit() }
        else { Text(timerInterval: session.start...session.start.addingTimeInterval(86_400), countsDown: false).monospacedDigit() }
    }
}
