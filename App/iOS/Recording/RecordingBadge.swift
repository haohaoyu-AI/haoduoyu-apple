import ActivityKit
import Foundation

/// 录音时锁屏和灵动岛上的计时。
@MainActor
final class RecordingBadge {
    struct Face: Sendable {
        let id: String
        let state: RecordingActivity.ContentState
    }

    private var last: Task<Void, Never>?

    /// nil 表示收走。一个接一个地办，不会后发先至。
    func show(_ face: Face?) {
        last = Task { [last] in
            await last?.value
            await Self.apply(face)
        }
    }

    nonisolated private static func apply(_ face: Face?) async {
        for activity in Activity<RecordingActivity>.activities where activity.attributes.id != face?.id { await activity.end(nil, dismissalPolicy: .immediate) }
        guard let face else { return }
        // 录着的时候每分钟报一次平安。三分钟没动静，多半是 App 被系统关了，锁屏上会写出来，不能让人以为还在录。
        let content = ActivityContent(state: face.state, staleDate: face.state.recording ? Date.now.addingTimeInterval(180) : nil, relevanceScore: 100)
        var found = false
        for activity in Activity<RecordingActivity>.activities where activity.activityState == .active || activity.activityState == .stale {
            await activity.update(content)
            found = true
        }
        // 主人可能关了“实时活动”，那就没有，录音照录。
        if !found, face.state.recording { _ = try? Activity.request(attributes: RecordingActivity(id: face.id), content: content, pushType: nil) }
    }
}
