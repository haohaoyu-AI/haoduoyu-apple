import AVFAudio
import UIKit

/// 录音的总管：同一时间只有一条在录。人点的、系统打断的、录满的，最后都走同一条收尾的路。
@MainActor
final class Recorder {
    static let resting = "课间休息，点继续接着录。"

    private let store: TakeStore
    private let source: any SoundSource
    private let reminders: Reminders
    private let badge = RecordingBadge()
    /// 状态变了，该告诉网页了。
    var changed: () -> Void = {}
    /// 麦克风打开、关上时各叫一次。
    var listening: (Bool) -> Void = { _ in }

    /// 占着录音的那一条，暂停时也算。
    private(set) var liveID: String?
    /// 意外暂停的原因。空的表示没有。
    private(set) var alarm = ""
    private var writer: TakeWriter?
    private var finishing = false
    private var watch: Task<Void, Never>?
    /// 不是人点的停。被来电、闹钟打断的，等它们结束自己接着录；麦克风掉了的，马上再接，接不上等打开 App 时再试。
    private var interrupted = false
    private var stoppedAt = Date.now
    private var comeback: Task<Void, Never>?
    /// 自己接上以后，说一声中间缺了多久。只说十分钟，也不存盘：App 要是接着被关掉，重开时该说的是“上次中断”。
    private var gap = (words: "", until: Date.distantPast)
    private var deaf = false

    init(store: TakeStore, source: any SoundSource, reminders: Reminders) {
        self.store = store
        self.source = source
        self.reminders = reminders
        // 上次没来得及收走的锁屏计时。
        badge.show(nil)
        source.onLoss = { [weak self] in self?.lost($0, comingBack: $1) }
        source.onReturn = { [weak self] in self?.comeBack() }
    }

    // MARK: 给网页看的

    var isRecording: Bool { writer != nil }
    func isRecording(_ id: String) -> Bool { liveID == id && writer != nil }
    func elapsed(_ take: Take) -> Int { isRecording(take.id) ? max(take.saved, writer?.progress.elapsed ?? 0) : take.saved }
    func level(_ id: String) -> Int { isRecording(id) ? writer?.progress.level ?? 0 : 0 }

    func warning(_ id: String) -> String {
        guard liveID == id else { return "" }
        guard let progress = writer?.progress else { return alarm }
        if deaf { return "麦克风没有收到声音，正在重试。录音还在继续。" }
        if progress.lastPart { return "暂停次数较多，下一次暂停或几分钟后将自动结束。" }
        if progress.elapsed >= TakeStore.longest - 300_000 { return "快满 3 小时了，录满会自动结束并整理。" }
        return gap.until > .now ? gap.words : ""
    }

    // MARK: 人点的

    /// 开始，或者接着录。没打开麦克风就停在那里，写明原因。
    func start(_ id: String) {
        guard liveID == nil || liveID == id else { return }
        guard let take = store.read(id), store.owns(take), !take.ended, writer == nil, !finishing else { return }
        liveID = id
        comeback?.cancel()
        do { try open(id) } catch { rest(because: Self.reason(error)) }
    }

    func pause(_ id: String) {
        guard isRecording(id) else { return }
        writer?.stop()
    }

    func finish(_ id: String) throws {
        // 先记下“要结束”，中途被杀也会在下次打开时收好尾。
        try store.update(id) { $0.finishing = true }
        guard liveID == id else { return try complete(id) }
        comeback?.cancel()
        finishing = true
        if let writer { writer.stop() } else { try complete(id) }
    }

    /// 退出登录或换了人：马上停下，录到的留在原来那个人名下。
    func freeze() {
        if let writer {
            writer.stop()
            reminders.say("登录状态变了，录音已停下并存在手机里，归原来的账号。")
        } else { release() }
    }

    /// 回到前台。被打断以后一直没接上的，再试一次。
    func appear() { if interrupted { comeBack() } }

    // MARK: 内部

    /// 真的打开麦克风。没打开就抛错，什么都没变。
    private func open(_ id: String) throws {
        try store.recover(id)
        guard store.read(id)?.ended == false else { return release() }
        let writer = try TakeWriter(store: store, id: id) { [weak self] ending in
            Task { @MainActor in self?.stopped(ending) }
        }
        try source.start { writer.hear($0) }
        self.writer = writer
        _ = try? store.update(id) { $0.tip = "" }
        alarm = ""
        gap.until = .distantPast
        interrupted = false
        deaf = false
        allowSounds(false)
        reminders.cancel()
        reminders.keepGuard()
        keepWatch(writer)
        showBadge()
        listening(true)
        changed()
    }

    private static func reason(_ error: any Error) -> String {
        if let problem = error as? TakeStore.Problem { return problem.text }
        let busy = [AVAudioSession.ErrorCode.insufficientPriority, .cannotInterruptOthers, .cannotStartRecording, .isBusy].map(\.rawValue)
        return busy.contains((error as NSError).code) ? "正在通话或别的应用在用麦克风，结束后点「继续」。" : "麦克风不可用，请检查后点「继续」。"
    }

    private func showBadge() {
        guard let id = liveID, let take = store.read(id) else { return badge.show(nil) }
        badge.show(RecordingBadge.Face(id: id, state: RecordingActivity.ContentState(
            recording: isRecording, elapsed: elapsed(take) / 1000, asOf: .now, note: isRecording ? "" : alarm)))
    }

    /// 每秒看一眼。声音断了没人说：5 秒没有新声音就重新接一次，再过 5 秒还没有，就当麦克风没了。
    private func keepWatch(_ writer: TakeWriter) {
        watch?.cancel()
        watch = Task { [weak self] in
            var last = -1, quiet = 0, ticks = 0, warned = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.writer === writer, !Task.isCancelled else { return }
                let now = writer.progress
                quiet = now.elapsed == last ? quiet + 1 : 0
                last = now.elapsed
                if quiet == 5 { try? source.reconnect() }
                if quiet >= 10 { return lost(Microphone.dropped, comingBack: true) }
                listenForSilence(now.silent)
                if !warned, now.elapsed >= TakeStore.longest - 300_000 {
                    warned = true
                    reminders.say("快满 3 小时了，录满会自动结束并整理。")
                }
                ticks += 1
                if ticks % 60 == 0 {
                    showBadge()
                    // 声音真的在往磁盘上走，才往后推。
                    if quiet == 0 { reminders.keepGuard() }
                }
            }
        }
    }

    /// 有的手机锁屏久了，麦克风还“开着”，交来的却全是零。重新接一次，接不好就叫人。
    private func listenForSilence(_ silent: Int) {
        if silent >= 5000, silent / 1000 % 30 == 5 { try? source.reconnect() }
        let now = silent >= 15_000
        guard now != deaf else { return }
        deaf = now
        // 录着音的时候，系统平时不放提示音，也不震。这会儿反正没录到声音，放开它，锁着屏也听得见提醒。
        allowSounds(now)
        if now { reminders.silent() } else { reminders.heardAgain() }
        changed()
    }

    private func allowSounds(_ allowed: Bool) { try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(allowed) }

    /// comingBack：过后能自己接着录。对方用完麦克风会还回来的，或者只是掉了线的。
    private func lost(_ reason: String, comingBack: Bool) {
        guard let writer else { return }
        alarm = "录音已暂停。" + reason
        interrupted = comingBack
        stoppedAt = .now
        writer.stop()
    }

    /// 打断结束了，或者回到前台：人多半以为还在录，自己接着录。对方不一定马上放手，隔一会儿再试，共五次。
    private func comeBack() {
        guard interrupted, let id = liveID, !finishing else { return }
        comeback?.cancel()
        // 隔了一个多小时才回来，多半早下课了，不能自己又录起来。
        guard Date.now.timeIntervalSince(stoppedAt) < 3600 else {
            interrupted = false
            return rest(because: "录音已暂停。中断得比较久，要接着录请点「继续」。")
        }
        let time = BackgroundTime("接着录音")
        comeback = Task { [weak self] in
            defer { time.giveBack() }
            for wait in [0.2, 1, 2, 5, 12] {
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled, interrupted, liveID == id, !finishing else { return }
                // 上一段还在收尾。
                guard writer == nil else { continue }
                let away = Int(Date.now.timeIntervalSince(stoppedAt))
                guard (try? open(id)) != nil else { continue }
                // 中间断过，要让人知道缺了多少。
                gap = ("刚才中断了\(away < 60 ? " \(max(1, away)) 秒" : " \(away / 60) 分钟")，已自动接着录。", Date.now.addingTimeInterval(600))
                return changed()
            }
            guard let self, !Task.isCancelled, interrupted, liveID == id else { return }
            // interrupted 留着：电话还没挂、手机锁着，这时本来就接不上。挂断时、打开 App 时会再来试。
            rest(because: "录音已暂停。没能自动接上，请点「继续」。")
            reminders.interrupted()
        }
    }

    private func stopped(_ ending: TakeWriter.Ending) {
        watch?.cancel()
        source.stop()
        writer = nil
        deaf = false
        listening(false)
        guard let id = liveID, let take = store.read(id), store.owns(take) else { return release() }
        if finishing || take.finishing || ending == .full || TakeStore.isFull(take) {
            do { try complete(id) } catch { release() }
            if ending == .full { reminders.say("录满 3 小时，已自动结束。点此选择日记或长录音。") }
            return
        }
        if case .problem(let reason) = ending { alarm = "录音已暂停。" + reason }
        rest(because: alarm)
        if !alarm.isEmpty { reminders.interrupted() }
        // 麦克风掉了的没人会来说“好了”，自己马上去接。被来电打断的，要等系统说打断结束。
        if interrupted, !source.isTaken { comeBack() }
    }

    /// 停在这里等人来点。reason 是空的，就是人自己点的暂停。
    private func rest(because reason: String) {
        alarm = reason
        reminders.cancel()
        // 会自己接着录的，那句话只在 App 活着时说（见 warning）。App 要是接着被关掉，就没人来接了，重开时该说的是“上次中断”。
        if let id = liveID { _ = try? store.update(id) { $0.tip = reason.isEmpty ? Self.resting : interrupted ? "" : reason } }
        showBadge()
        changed()
    }

    private func complete(_ id: String) throws {
        // 没到 ended，下次打开会接着收，所以这里失败也不丢。
        defer { release() }
        try store.recover(id)
        if store.read(id)?.ended == false { try store.end(id) }
    }

    private func release() {
        comeback?.cancel()
        interrupted = false
        liveID = nil
        finishing = false
        alarm = ""
        reminders.cancel()
        badge.show(nil)
        changed()
    }
}
