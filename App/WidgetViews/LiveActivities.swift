#if DEBUG || WIDGET_EXTENSION
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// 专注时，锁屏和灵动岛上的计时。
struct FocusLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FocusActivity.self) { context in
            FocusBanner(state: context.state, epoch: context.attributes.epoch, stale: context.isStale)
                .activityBackgroundTint(Paint.ink)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(Route.focus.url)
        } dynamicIsland: { context in
            let session = context.state.session
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: symbol(context.state)).foregroundStyle(Paint.glow).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.center) { Text(session.title).font(.system(size: 15, weight: .medium)).lineLimit(1).privacySensitive() }
                DynamicIslandExpandedRegion(.trailing) { FocusTime(state: context.state).font(.system(size: 17, weight: .semibold)).frame(maxWidth: 72, alignment: .trailing) }
                DynamicIslandExpandedRegion(.bottom) { if !context.state.done { FocusButtons(session: session, epoch: context.attributes.epoch) } }
            } compactLeading: {
                Image(systemName: symbol(context.state)).foregroundStyle(Paint.glow)
            } compactTrailing: {
                FocusTime(state: context.state).frame(maxWidth: 52).multilineTextAlignment(.trailing)
            } minimal: {
                Image(systemName: symbol(context.state)).foregroundStyle(Paint.glow)
            }
            .widgetURL(Route.focus.url)
        }
    }

    private func symbol(_ state: FocusActivity.ContentState) -> String { state.done ? "checkmark" : state.session.running ? "timer" : "pause.fill" }
}

struct FocusBanner: View {
    let state: FocusActivity.ContentState
    let epoch: Int
    /// 到点了，或者两小时没核对过。
    let stale: Bool

    private var session: FocusSession { state.session }
    private var over: Bool { state.done || stale && session.isOver(at: .now) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).font(.system(size: 16, weight: .semibold)).lineLimit(1).privacySensitive()
                    Text(over ? "本次 \(FocusSession.words(session.limit))" : caption).font(.system(size: 13)).foregroundStyle(Paint.glow)
                }
                Spacer(minLength: 8)
                if over { Text("时间到了").font(.system(size: 20, weight: .semibold)) }
                else { FocusTime(state: state).font(.system(size: 30, weight: .medium)).multilineTextAlignment(.trailing).frame(maxWidth: 130, alignment: .trailing) }
            }
            if !over, session.running, let end = session.end { ProgressView(timerInterval: session.start...end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }.tint(Paint.glow) }
            if !state.done { FocusButtons(session: session, epoch: epoch, over: over) }
        }
        .foregroundStyle(.white)
        .padding(16)
    }

    private var caption: String {
        if stale { return "两小时没核对过，点开看看" }
        return !session.running ? "已暂停" : session.planned == nil ? "已专注" : "剩余"
    }
}

private struct FocusTime: View {
    let state: FocusActivity.ContentState

    var body: some View {
        let session = state.session
        if state.done { Text(FocusSession.clock(session.limit)).monospacedDigit() }
        else if session.running { FocusClock(session: session) }
        else { Text(FocusSession.clock(session.planned.map { max(0, $0 - session.focused) } ?? session.focused)).monospacedDigit() }
    }
}

private struct FocusButtons: View {
    let session: FocusSession
    let epoch: Int
    var over = false

    var body: some View {
        HStack(spacing: 10) {
            if !over { BannerButton(name: session.running ? "暂停" : "继续", intent: FocusIntent(session.running ? .pause : .resume, session, epoch: epoch)) }
            BannerButton(name: "结束", intent: FocusIntent(.finish, session, epoch: epoch))
        }
    }
}

struct BannerButton<Action: AppIntent>: View {
    let name: String
    let intent: Action

    var body: some View {
        Button(intent: intent) { Text(name).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 36).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// 录音时，锁屏和灵动岛上的计时。不写课名，锁着屏谁都看得见。
struct RecordingLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivity.self) { context in
            RecordingBanner(state: context.state, stale: context.isStale)
                .activityBackgroundTint(Paint.ink)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(Route.todos.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { RecordingMark(recording: context.state.recording).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.center) { Text(context.state.recording ? "正在录音" : "录音已暂停").font(.system(size: 15, weight: .medium)) }
                DynamicIslandExpandedRegion(.trailing) { if !context.isStale { RecordingTime(state: context.state).font(.system(size: 17, weight: .semibold)).frame(maxWidth: 72, alignment: .trailing) } }
                DynamicIslandExpandedRegion(.bottom) { Text(RecordingBanner.words(context.state, stale: context.isStale)).font(.system(size: 13)).foregroundStyle(Paint.glow) }
            } compactLeading: {
                RecordingMark(recording: context.state.recording && !context.isStale)
            } compactTrailing: {
                if context.isStale { Text("已断") } else { RecordingTime(state: context.state).frame(maxWidth: 52).multilineTextAlignment(.trailing) }
            } minimal: {
                RecordingMark(recording: context.state.recording && !context.isStale)
            }
            .widgetURL(Route.todos.url)
        }
    }
}

struct RecordingBanner: View {
    let state: RecordingActivity.ContentState
    /// 录着的时候 App 每分钟报一次平安，三分钟没报就是出事了。
    let stale: Bool

    static func words(_ state: RecordingActivity.ContentState, stale: Bool) -> String {
        if stale { return "录到的都在，点开接着录" }
        if !state.note.isEmpty { return state.note }
        return state.recording ? "锁屏也在录，点开可以暂停或完成" : "点开继续或完成"
    }

    var body: some View {
        HStack {
            RecordingMark(recording: state.recording && !stale).font(.system(size: 20))
            VStack(alignment: .leading, spacing: 2) {
                Text(stale ? "录音可能断了" : state.recording ? "正在录音" : "录音已暂停").font(.system(size: 16, weight: .semibold))
                Text(Self.words(state, stale: stale)).font(.system(size: 13)).foregroundStyle(Paint.glow)
            }
            Spacer(minLength: 8)
            if !stale { RecordingTime(state: state).font(.system(size: 28, weight: .medium)).multilineTextAlignment(.trailing).frame(maxWidth: 120, alignment: .trailing) }
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

private struct RecordingMark: View {
    let recording: Bool
    var body: some View { Image(systemName: recording ? "waveform" : "pause.fill").foregroundStyle(recording ? .red : Paint.glow) }
}

private struct RecordingTime: View {
    let state: RecordingActivity.ContentState

    var body: some View {
        if state.recording {
            let start = state.asOf.addingTimeInterval(-Double(state.elapsed))
            Text(timerInterval: start...start.addingTimeInterval(4 * 3600), countsDown: false).monospacedDigit()
        } else { Text(FocusSession.clock(state.elapsed)).monospacedDigit() }
    }
}
#endif
