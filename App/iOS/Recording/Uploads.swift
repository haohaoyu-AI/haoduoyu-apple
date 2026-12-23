import BackgroundTasks
import Network
import UIKit

/// 什么时候去传：登录核对好、选好种类、联上网、回到前台、到了该重试的时间。
/// 切走、锁屏以后也接着传：先向系统申请看得见进度的长任务；申请不到，就用切走后的那几十秒；还没传完，系统有空时再叫醒一次。
@MainActor
final class Uploads {
    /// Info.plist 里登记的是 xyz.haoduoyu.apple.upload.*，每次用一个新编号。
    private static let longTask = "xyz.haoduoyu.apple.upload.", laterTask = "xyz.haoduoyu.apple.later"

    private let store: TakeStore
    private let uploader: Uploader
    private let monitor = NWPathMonitor()
    private let relay: Relay
    private(set) var online = true
    /// 有一条往前走了一步。
    var changed: () -> Void = {}
    /// 正在传的那一条。
    private(set) var sending: String?
    private var sendingSince: Date?
    private var timer: Task<Void, Never>?
    private var waiters = 0
    private var holding = UIBackgroundTaskIdentifier.invalid
    private var carried: Handed?
    /// 长任务开始时一共要传多少毫秒的声音。
    private var load = 0

    init(store: TakeStore, cookie: @escaping @Sendable () async -> String?) {
        let relay = Relay()
        self.relay = relay
        self.store = store
        uploader = Uploader(store: store, site: SiteClient(origin: Site.origin.absoluteString), cookie: cookie, changed: { id in
            Task { @MainActor in relay.uploads?.stepped(id) }
        })
        relay.uploads = self
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in relay.uploads?.networkChanged(online) }
        }
        monitor.start(queue: .main)
        // 这一种必须在 App 启动完之前登记。
        register(Self.laterTask)
    }

    /// 上传那边和系统回调都不认得这个类，隔着它传话。
    @MainActor private final class Relay { weak var uploads: Uploads? }

    private func networkChanged(_ now: Bool) {
        let back = now && !online
        online = now
        changed()
        if back { go() }
    }

    func signedIn() { work { await $0.signedIn() } }

    /// byHand：人刚点了“完成”或“重试”。只有这时系统才肯给长任务。
    func go(byHand: Bool = false) {
        if byHand { askForLongTask() }
        work { await $0.wake() }
    }

    private func work(_ job: @escaping @Sendable (Uploader) async -> Void) {
        timer?.cancel()
        hold()
        askForLaterFirst()
        Task {
            await job(uploader)
            await planNext()
            letGo()
            changed()
        }
    }

    // MARK: 切走以后

    /// 几件活可能叠在一起，最后一件做完才把后台时间还给系统。
    private func hold() {
        waiters += 1
        guard holding == .invalid else { return }
        holding = UIApplication.shared.beginBackgroundTask(withName: "上传录音") { [weak self] in
            MainActor.assumeIsolated { self?.giveBack() }
        }
    }

    private func letGo() {
        waiters -= 1
        if waiters == 0 { giveBack() }
    }

    private func giveBack() {
        guard holding != .invalid else { return }
        UIApplication.shared.endBackgroundTask(holding)
        holding = .invalid
    }

    /// 还有没交完的：声音没传完，或者只差最后收尾那一步。
    private var unfinished: Bool {
        store.mine().contains { $0.ended && !$0.isPending && !$0.blocked && !$0.site && !$0.deleting && $0.saved > 0 }
    }

    /// 还差多少毫秒的声音没传。
    private var remaining: Int {
        store.mine().filter { $0.ended && !$0.isPending && !$0.blocked && !$0.site && !$0.deleting }.reduce(0) { sum, take in
            guard take.parts.indices.contains(take.sent) else { return sum + take.saved - take.uploaded }
            // 正在传的那一段，按放好了几小块折算。
            let part = take.parts[take.sent], placed = min(part.size, take.block * Uploader.block)
            return sum + take.saved - take.uploaded - part.duration * placed / max(1, part.size)
        }
    }

    /// 系统交来的一件活。只能说一次“做完了”，说两次会出错。
    @MainActor private final class Handed {
        let task: BGTask
        private(set) var over = false
        init(_ task: BGTask) { self.task = task }
        func done(_ success: Bool) {
            guard !over else { return }
            over = true
            task.setTaskCompleted(success: success)
        }
    }

    private struct Passing: @unchecked Sendable { let task: BGTask }

    private func register(_ name: String) {
        let passer = relay
        BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { task in
            let passing = Passing(task: task)
            MainActor.assumeIsolated { passer.uploads?.woken(Handed(passing.task)) }
        }
    }

    private func askForLongTask() {
        guard carried == nil, remaining > 0 else { return }
        // 同一个编号登记两次，系统会直接关掉 App，所以每次换新的。
        let name = Self.longTask + UUID().uuidString.lowercased()
        register(name)
        do { try BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(identifier: name, title: "上传录音", subtitle: "切走也会接着传")) }
        catch { problem = "长任务没申请到：\(error)" }
    }

    /// 最近一次系统不肯给后台时间的原因，排查用。
    private(set) var problem = ""

    private func woken(_ handed: Handed) {
        askForLaterFirst()
        if let long = handed.task as? BGContinuedProcessingTask {
            carried = handed
            load = max(1, remaining)
            long.progress.totalUnitCount = Int64(load)
        }
        // 系统要收回时间，或者人在进度条上点了取消：手上这段断了没关系，下次从断的那一小块接着来。
        handed.task.expirationHandler = { [weak self] in
            Task { @MainActor in
                if self?.carried === handed { self?.carried = nil }
                handed.done(false)
            }
        }
        Task {
            await uploader.wake()
            // 断一下网、网站忙一下，不等于传完了。时间还在手里，就等到点再试，直到交完，或系统来收。
            while !handed.over, unfinished, let next = await uploader.nextTime() {
                let wait = Double(next) / 1000 - Date.now.timeIntervalSince1970
                guard wait < 600 else { break }
                try? await Task.sleep(for: .seconds(max(1, wait)))
                await uploader.wake()
            }
            await planNext()
            if carried === handed { carried = nil }
            handed.done(!unfinished)
        }
    }

    private func stepped(_ id: String?) {
        sending = id
        sendingSince = id == nil ? nil : sendingSince ?? .now
        // 正开着 App 传的时候别自动锁屏，锁了就传不快了。最多撑 20 分钟。
        UIApplication.shared.isIdleTimerDisabled = sendingSince.map { Date.now.timeIntervalSince($0) < 1200 } ?? false
        if let long = carried?.task as? BGContinuedProcessingTask {
            long.progress.completedUnitCount = Int64(max(0, load - remaining))
            long.updateTitle("上传录音", subtitle: "还剩 \(max(1, remaining / 60_000)) 分钟的录音")
        }
        changed()
    }

    /// App 开着就到点再试；关了以后，请系统在有网、有空时叫醒一次。
    private func planNext() async {
        guard let next = await uploader.nextTime() else { return }
        let date = Date(timeIntervalSince1970: max(Double(next) / 1000, Date.now.timeIntervalSince1970 + 1))
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(date.timeIntervalSinceNow))
            if !Task.isCancelled { self?.go() }
        }
        askForLater(date)
    }

    /// 动手传之前先约好下次：传到一半被系统停下，后面的话就轮不到说了。顺利传完以后，planNext 会换成准确的时间。
    private func askForLaterFirst() { if unfinished { askForLater(.now.addingTimeInterval(900)) } }

    /// 同一个名字只留最后一次约的。
    private func askForLater(_ date: Date) {
        let later = BGProcessingTaskRequest(identifier: Self.laterTask)
        later.requiresNetworkConnectivity = true
        later.earliestBeginDate = date
        try? BGTaskScheduler.shared.submit(later)
    }
}
