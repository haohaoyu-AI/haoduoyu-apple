#if DEBUG || WIDGET_EXTENSION
import AppIntents
import SwiftUI
import WidgetKit

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        // 这个名字装上以后不能改，改了主人桌面上的小组件会消失。
        AppIntentConfiguration(kind: "xyz.haoduoyu.today", intent: ChooseTagIntent.self, provider: TodayProvider()) { TodayWidgetView(entry: $0) }
            .configurationDisplayName("今日待办")
            .description("看今天的待办，点圆圈就勾完成。也能开始、暂停专注。")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
            .contentMarginsDisabled()
    }
}

struct TodayEntry: TimelineEntry {
    let date: Date
    let state: Today.State
    var tag = TodayCard.all

    /// 选小组件时给人看的样子，内容是编的。
    static var sample: TodayEntry {
        var content = TodayContent()
        let now = Date.now
        content.day = Beijing.day(now)
        content.rows = [("整理下周选题", "工作"), ("给相机充电", "生活"), ("去取快递", "生活")].enumerated().map {
            TodayContent.Row(id: String($0.offset), text: $0.element.0, version: 1, tag: $0.element.1)
        }
        content.focusDay = content.day
        content.focusToday = 2760
        content.updatedAt = now
        content.verifiedAt = now
        return TodayEntry(date: now, state: .ready(content, epoch: 0))
    }
}

struct TodayProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { .sample }

    func snapshot(for configuration: ChooseTagIntent, in context: Context) async -> TodayEntry {
        context.isPreview ? .sample : TodayEntry(date: .now, state: await Today.shared.state, tag: configuration.tag ?? TodayCard.all)
    }

    func timeline(for configuration: ChooseTagIntent, in context: Context) async -> Timeline<TodayEntry> {
        // 一分钟内刚取过就不再问：桌面上放几个、连着勾几条，都不用多问。
        await Today.shared.refresh(ifOlderThan: 60)
        let state = await Today.shared.state, plan = TodayPlan(state, now: .now)
        let entries = plan.moments.map { TodayEntry(date: $0, state: state, tag: configuration.tag ?? TodayCard.all) }
        return Timeline(entries: entries, policy: plan.reload.map { .after($0) } ?? .never)
    }
}

struct TodayWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    @Environment(\.showsWidgetContainerBackground) private var hasBackground
    let entry: TodayEntry

    var body: some View {
        TodayCardView(entry: entry, family: family)
            // 横着充电时的待机屏会拿掉底色，背后是黑的，字要用浅色。
            .environment(\.colorScheme, hasBackground ? scheme : .dark)
            .containerBackground(for: .widget) { Paint.surface }
            .widgetURL(Route.todos.url)
    }
}

/// family 单独传进来，云端截图时才能指定画哪种大小。
struct TodayCardView: View {
    @Environment(\.widgetRenderingMode) private var mode
    let entry: TodayEntry
    let family: WidgetFamily

    private var card: TodayCard { TodayCard(entry.state, tag: entry.tag, now: entry.date) }
    private var small: Bool { family == .systemSmall }
    /// 小号和中号矮一点，三条正好放得下。
    private var rowHeight: CGFloat { family == .systemLarge ? 26 : 24 }
    private var epoch: Int { if case .ready(_, let epoch) = entry.state { epoch } else { 0 } }

    var body: some View {
        switch family {
        case .accessoryInline: Text(inline)
        case .accessoryCircular: circle
        case .accessoryRectangular: strip
        default: tile
        }
    }

    // MARK: 桌面

    private var tile: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                // 小号一行放不下两样：平时写标题，没刷新成或有话要说时换成那句话。
                if small, card.stampMatters { stamp(12) } else {
                    Text(card.heading).font(.system(size: 14, weight: .semibold)).foregroundStyle(Paint.accent).lineLimit(1).minimumScaleFactor(0.8).widgetAccentable()
                }
                Spacer(minLength: 0)
                if !small { stamp(11) }
                if card.count != nil {
                    Link(destination: Route.add.url) {
                        Image(systemName: "plus").font(.system(size: 15, weight: .semibold)).foregroundStyle(Paint.accent).frame(width: 26, height: 22).contentShape(Rectangle())
                    }
                    .accessibilityLabel("新增待办")
                    .widgetAccentable()
                }
            }
            if card.rows.isEmpty {
                Text(card.empty).font(.system(size: 14)).foregroundStyle(Paint.quiet).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if family == .systemLarge {
                ViewThatFits(in: .vertical) { list(9); list(8); list(7); list(6); list(5); list(4) }.frame(maxHeight: .infinity, alignment: .top)
            } else {
                ViewThatFits(in: .vertical) { list(3); list(2); list(1) }.frame(maxHeight: .infinity, alignment: .top)
            }
            if let focus = card.focus { FocusLine(focus: focus, epoch: epoch, small: small, outlined: mode == .accented) }
        }
        .foregroundStyle(Paint.text)
        .padding(12)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func stamp(_ size: CGFloat) -> some View {
        Text(card.stamp).font(.system(size: size)).foregroundStyle(Paint.quiet).lineLimit(1).minimumScaleFactor(0.8)
    }

    private func list(_ most: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(card.rows.prefix(most)) { row($0) }
            if !small, card.rows.count > most {
                Text("还有 \(card.rows.count - most) 条").font(.system(size: 12)).foregroundStyle(Paint.quiet).padding(.leading, card.canTick ? 32 : 0)
            }
        }
    }

    private func row(_ row: TodayContent.Row) -> some View {
        HStack(spacing: 6) {
            if card.canTick {
                Toggle(isOn: false, intent: CompleteTodoIntent(row, day: Beijing.day(entry.date), epoch: epoch)) { Text("勾选完成：\(row.text)") }
                    .toggleStyle(CheckStyle(height: rowHeight))
                    .widgetAccentable()
            }
            Text(row.text).font(.system(size: 14)).lineLimit(family == .systemLarge ? 2 : 1).privacySensitive()
            Spacer(minLength: 0)
            if !small, !row.tally.isEmpty { Text(row.tally).font(.system(size: 12)).monospacedDigit().foregroundStyle(Paint.quiet) }
            if !small, !row.tag.isEmpty { Text(row.tag).font(.system(size: 11)).foregroundStyle(Paint.quiet).lineLimit(1) }
        }
        .frame(minHeight: rowHeight)
    }

    // MARK: 锁屏

    private var inline: String {
        guard let count = card.count else { return card.heading }
        guard case .idle(let total) = card.focus, total != "—" else { return "待办 \(count) 条" }
        return "待办 \(count) 条 · 专注 \(total)"
    }

    private var circle: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Text(card.count.map(String.init) ?? "—").font(.system(size: 22, weight: .semibold)).widgetAccentable()
                Text("待办").font(.system(size: 11))
            }
        }
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(card.count == nil && entry.state == .signedOut ? "好多鱼 · 未登录" : card.heading).font(.system(size: 13, weight: .semibold)).widgetAccentable()
            if card.rows.isEmpty { Text(card.empty).font(.system(size: 13)).lineLimit(2) }
            ForEach(card.rows.prefix(2)) { Text($0.text).font(.system(size: 13)).lineLimit(1).privacySensitive() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// 点下去马上显示打上了勾，网站那边随后才办。
private struct CheckStyle: ToggleStyle {
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 18)).foregroundStyle(Paint.accent).frame(width: 26, height: height).contentShape(Rectangle())
            .accessibilityRepresentation { configuration.label }
    }
}

/// 最下面那一条：今天专注多久，或者正在进行的那一次。
private struct FocusLine: View {
    let focus: TodayCard.Focus
    let epoch: Int
    let small: Bool
    /// 桌面换成单色时，深色底会变成一块白，只画边框。
    let outlined: Bool

    private var active: Bool { if case .idle = focus { false } else { true } }

    var body: some View {
        HStack(spacing: 6) {
            switch focus {
            case .idle(let total):
                Text(small ? total : "今日专注 \(total)")
                Spacer(minLength: 0)
                button(small ? "专注" : "开始专注", .start)
            case .running(let session):
                if !small { Text("专注中").foregroundStyle(outlined ? .primary : Paint.glow) }
                FocusClock(session: session).frame(maxWidth: 64, alignment: .leading).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                button("暂停", .pause, session)
                if !small { button("结束", .finish, session) }
            case .paused(let session, let clock):
                Text(small ? clock : "已暂停 \(clock)").monospacedDigit()
                Spacer(minLength: 0)
                button("继续", .resume, session)
                if !small { button("结束", .finish, session) }
            case .over(let session):
                Text("时间到了")
                Spacer(minLength: 0)
                button("结束", .finish, session)
            case .ending: Text("已结束 · 待同步")
            }
        }
        .font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(outlined ? Color.primary : active ? .white : Paint.bandText)
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 10)
            if outlined { shape.stroke(.primary.opacity(0.4)) } else { shape.fill(active ? Paint.ink : Paint.band) }
        }
    }

    private func button(_ name: String, _ action: Today.FocusAction, _ session: FocusSession? = nil) -> some View {
        Button(intent: FocusIntent(action, session, epoch: epoch)) {
            Text(name).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 8).frame(minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(outlined ? Color.primary : active ? Paint.glow : Paint.accent)
    }
}
#endif
