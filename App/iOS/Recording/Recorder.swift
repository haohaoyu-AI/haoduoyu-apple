import AVFAudio
import Foundation

/// 录音的总管：同一时间只有一条在录。人点的、系统打断的、录满的，最后都走同一条收尾的路。
@MainActor
final class Recorder {
    static let resting = "课间休息，点继续接着录。"

    private let store: TakeStore
    private let source: any SoundSource
    private let reminders: Reminders
    /// 状态变了，该告诉网页了。
    var changed: () -> Void = {}
    /// 一条录完了，编号。
    var finished: (String) -> Void = { _ in }

    /// 占着录音的那一条，暂停时也算。
    private(set) var liveID: String?
    /// 意外暂停的原因。空的表示没有。
    private(set) var alarm = ""
    private var writer: TakeWriter?
    private var finishing = false
    private var watch: Task<Void, Never>?
    private let badge = RecordingBadge()

    init(store: TakeStore, source: any SoundSource, reminders: Reminders) {
        self.store = store
        self.source = source
        self.reminders = reminders
        // 上次没来得及收走的锁屏计时。
        badge.show(nil)
        source.onLoss = { [weak self] in self?.lost($0) }
        source.onReturn = { [weak self] in self?.returned() }
    }

    // MARK: 给网页看的

    var isRecording: Bool { writer != nil }
    func isRecording(_ id: String) -> Bool { liveID == id && writer != nil }
    func elapsed(_ take: Take) -> Int { isRecording(take.id) ? max(take.saved, writer?.progress.elapsed ?? 0) : take.saved }
    func level(_ id: String) -> Int { isRecording(id) ? writer?.progress.level ?? 0 : 0 }

    func warning(_ id: String) -> String {
        guard liveID == id else { return "" }
        guard let progress = writer?.progress else { return alarm }
        if progress.lastPart { return "暂停次数较多，下一次暂停或几分钟后将自动结束。" }
        if progress.elapsed >= TakeStore.longest - 300_000 { return "快满 3 小时了，录满会自动结束并整理。" }
        return ""
    }

    // MARK: 人点的

    /// 开始，或者接着录。
    func start(_ id: String) throws {
        guard liveID == nil || liveID == id else { return }
        guard let take = store.read(id), store.owns(take), !take.ended, writer == nil, !finishing else { return }
        liveID = id
        try begin(id)
    }

    func pause(_ id: String) {
        guard isRecording(id) else { return }
        writer?.stop()
    }

    func finish(_ id: String) throws {
        // 先记下“要结束”，中途被杀也会在下次打开时收好尾。
        try store.update(id) { $0.finishing = true }
        guard liveID == id else { return try complete(id) }
        finishing = true
        if let writer { writer.stop() } else { try complete(id) }
    }

    /// 退出登录或换了人：马上停下，录到的留在原来那个人名下。
    func freeze() {
        if let writer { writer.stop() } else { release() }
    }

    // MARK: 内部

    private func begin(_ id: String) throws {
        try store.recover(id)
        guard store.read(id)?.ended == false else { return release() }
        try store.update(id) { $0.tip = "" }
        let writer = try TakeWriter(store: store, id: id) { [weak self] ending in
            Task { @MainActor in self?.stopped(ending) }
        }
        self.writer = writer
        do {
            try source.start { writer.hear($0) }
        } catch {
            // 一个字都没录到也走正常的收尾，状态才不会乱。
            alarm = (error as? TakeStore.Problem)?.text ?? "麦克风不可用，请检查后点「继续」。"
            writer.stop()
            return
        }
        alarm = ""
        reminders.cancel()
        keepWatch(writer)
        showBadge()
        changed()
    }

    private func showBadge() {
        guard let id = liveID, let take = store.read(id) else { return badge.show(nil) }
        badge.show(RecordingBadge.Face(id: id, state: RecordingActivity.ContentState(
            recording: isRecording, elapsed: elapsed(take) / 1000, asOf: .now, note: isRecording ? "" : alarm)))
    }

    /// 声音断了没人说：5 秒没有新声音就重新接一次，再过 5 秒还没有，就当麦克风没了。
    private func keepWatch(_ writer: TakeWriter) {
        watch?.cancel()
        watch = Task { [weak self] in
            var last = -1, quiet = 0, ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.writer === writer, !Task.isCancelled else { return }
                let now = writer.progress.elapsed
                quiet = now == last ? quiet + 1 : 0
                last = now
                if quiet == 5 { try? source.reconnect() }
                if quiet >= 10 { return lost(Microphone.unplugged) }
                ticks += 1
                if ticks % 60 == 0 { showBadge() }
            }
        }
    }

    private func lost(_ reason: String) {
        guard let writer else { return }
        alarm = "录音已暂停。" + reason
        writer.stop()
    }

    /// 来电挂了，系统说可以接着录：人多半以为还在录，那就接着录。
    private func returned() {
        guard let id = liveID, writer == nil, !alarm.isEmpty, !finishing else { return }
        try? begin(id)
    }

    private func stopped(_ ending: TakeWriter.Ending) {
        watch?.cancel()
        source.stop()
        writer = nil
        defer { changed() }
        guard let id = liveID, let take = store.read(id), store.owns(take) else { return release() }
        if finishing || take.finishing || ending == .full || TakeStore.isFull(take) {
            do { try complete(id) } catch { release() }
            if ending == .full { reminders.say("录满 3 小时，已自动结束并保存。") }
            return
        }
        if case .problem(let reason) = ending { alarm = "录音已暂停。" + reason }
        let tip = alarm.isEmpty ? Self.resting : alarm
        _ = try? store.update(id) { $0.tip = tip }
        showBadge()
        if !alarm.isEmpty { reminders.interrupted() }
    }

    private func complete(_ id: String) throws {
        // 没到 ended，下次打开会接着收，所以这里失败也不丢。
        defer { release() }
        try store.recover(id)
        if store.read(id)?.ended == false { try store.end(id) }
        finished(id)
    }

    private func release() {
        liveID = nil
        finishing = false
        alarm = ""
        reminders.cancel()
        badge.show(nil)
        changed()
    }
}
