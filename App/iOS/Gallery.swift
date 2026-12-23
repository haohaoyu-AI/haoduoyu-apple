#if DEBUG
import SwiftUI
import WidgetKit

/// 只编进测试版：把小组件和锁屏计时的各种样子摆在一页上，云端截图给人看。
struct Gallery: View {
    let page: Int

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                switch page {
                case 1: tiles
                case 2: tiles.environment(\.colorScheme, .dark)
                case 3: odd
                case 4: banners
                default: recordings
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 60)
        }
        .background(page == 2 ? Color(white: 0.05) : Color(white: 0.8))
        .ignoresSafeArea()
    }

    private func tile(_ entry: TodayEntry, _ family: WidgetFamily, _ width: CGFloat, _ height: CGFloat) -> some View {
        TodayCardView(entry: entry, family: family).frame(width: width, height: height).background(Paint.surface).clipShape(RoundedRectangle(cornerRadius: 24))
    }

    private var tiles: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                tile(.sample, .systemSmall, 158, 158)
                tile(.made(3, .running), .systemSmall, 158, 158)
            }
            tile(.sample, .systemMedium, 338, 158)
            tile(.made(7, .paused), .systemMedium, 338, 158)
            tile(.made(12, .running), .systemLarge, 338, 354)
        }
    }

    /// 不常见的：没登录、没取到、都做完了、隔夜、很长的字、最小的屏幕。
    private var odd: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                tile(TodayEntry(date: .now, state: .signedOut), .systemSmall, 158, 158)
                tile(.made(0, nil), .systemSmall, 158, 158)
            }
            HStack(spacing: 12) {
                tile(.made(3, .over), .systemSmall, 141, 141)
                tile(.made(3, .ending, failed: true), .systemSmall, 141, 141)
            }
            tile(.made(5, nil, failed: true, long: true), .systemMedium, 292, 141)
            tile(.made(5, nil, yesterday: true), .systemMedium, 338, 158)
            tile(TodayEntry(date: .now, state: .ready(TodayContent(), epoch: 1)), .systemMedium, 338, 158)
        }
    }

    private var banners: some View {
        VStack(spacing: 12) {
            HStack(spacing: 24) {
                TodayCardView(entry: .sample, family: .accessoryRectangular).frame(width: 160, height: 72)
                TodayCardView(entry: .sample, family: .accessoryCircular).frame(width: 72, height: 72)
            }
            .foregroundStyle(.white).padding(12).background(.black, in: RoundedRectangle(cornerRadius: 24))
            ForEach([TodayEntry.Kind.running, .open, .paused, .over], id: \.self) { kind in
                banner(FocusBanner(state: .init(session: kind.session!), epoch: 1, stale: kind == .over))
            }
        }
    }

    private var recordings: some View {
        VStack(spacing: 12) {
            banner(RecordingBanner(state: .init(recording: true, elapsed: 754, asOf: .now), stale: false))
            banner(RecordingBanner(state: .init(recording: false, elapsed: 3912, asOf: .now, note: "录音已暂停。" + Microphone.interrupted), stale: false))
            banner(RecordingBanner(state: .init(recording: true, elapsed: 754, asOf: .now), stale: true))
        }
    }

    private func banner(_ view: some View) -> some View { view.frame(width: 371).background(Paint.ink).clipShape(RoundedRectangle(cornerRadius: 24)) }
}

private extension TodayEntry {
    enum Kind { case running, open, paused, over, ending
        var session: FocusSession? {
            let now = Date.now
            return switch self {
            case .running: FocusSession(id: "a", version: 1, running: true, title: "整理下周选题", planned: 1500, focused: 400, asOf: now)
            case .open: FocusSession(id: "a", version: 1, running: true, title: "专注", planned: nil, focused: 3700, asOf: now)
            case .paused: FocusSession(id: "a", version: 2, running: false, title: "整理下周选题", planned: 1500, focused: 746, asOf: now)
            case .over: FocusSession(id: "a", version: 1, running: true, title: "整理下周选题", planned: 1500, focused: 1500, asOf: now.addingTimeInterval(-60))
            case .ending: nil
            }
        }
    }

    static func made(_ count: Int, _ kind: Kind?, failed: Bool = false, long: Bool = false, yesterday: Bool = false) -> TodayEntry {
        var content = TodayContent()
        let now = Date.now, texts = ["整理下周选题", "给相机充电", "去取快递", "回复编辑的排期邮件", "把上周的录音归类", "交电费", "约牙医", "买牛奶和鸡蛋", "写封面文案", "退掉多买的数据线", "看完剩下的稿子", "给家里打电话"]
        content.day = Beijing.day(yesterday ? now.addingTimeInterval(-86_400) : now)
        content.rows = texts.prefix(count).enumerated().map { index, text in
            TodayContent.Row(id: String(index), text: long ? text + "，顺便把去年的旧资料也一起找出来核对一遍再决定留不留" : text, version: 1,
                             tag: index % 3 == 2 ? "" : index % 2 == 0 ? "工作" : "生活", tally: index == 1 ? "2/5" : "")
        }
        content.focusDay = content.day
        content.focusToday = 2760
        content.focus = kind?.session
        if kind == .ending { content.ending = TodayContent.Ending(id: "a", version: 1, at: now) }
        content.updatedAt = failed ? now.addingTimeInterval(-7200) : now
        content.verifiedAt = now
        content.failedAt = failed ? now : nil
        return TodayEntry(date: now, state: .ready(content, epoch: 1))
    }
}
#endif
