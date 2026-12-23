import BackgroundTasks
import Network
import UIKit

/// 什么时候去传：登录核对好、选好种类、联上网、回到前台、到了该重试的时间。
/// 切走、锁屏以后也接着传：先向系统申请看得见进度的长任务；申请不到，就用切走后的那几十秒；还没传完，系统有空时再叫醒一次。
@MainActor
final class Uploads {
    private static let longTask = "xyz.haoduoyu.apple.upload", laterTask = "xyz.haoduoyu.apple.later"

    private let store: TakeStore
    private let uploader: Uploader
    private let monitor = NWPathMonitor()
    private(set) var online = true
    /// 有一条往前走了一步。
    var changed: () -> Void = {}
    /// 正在传的那一条。
    private(set) var sending: String?
    private var timer: Task<Void, Never>?
    private var holding = UIBackgroundTaskIdentifier.invalid
    private var carried: BGContinuedProcessingTask?
    /// 长任务开始时一共要传多少毫秒的声音。
    private var load = 0

    init(store: TakeStore, cookie: @escaping @Sendable () async -> String?) {
        let relay = Relay()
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
        for name in [Self.longTask, Self.laterTask] {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { task in
                let handed = Handed(task: task)
                MainActor.assumeIsolated { relay.uploads?.woken(handed.task) }
            }
        }
    }

    /// 上传那边和系统回调都不认得这个类，隔着它传话。
    @MainActor private final class Relay { weak var uploads: Uploads? }
    private struct Handed: @unchecked Sendable { let task: BGTask }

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
        Task {
            await job(uploader)
            letGo()
            await planNext()
            changed()
        }
    }

    // MARK: 切走以后

    private func hold() {
        guard holding == .invalid else { return }
        holding = UIApplication.shared.beginBackgroundTask(withName: "上传录音") { [weak self] in
            MainActor.assumeIsolated { self?.letGo() }
        }
    }

    private func letGo() {
        guard holding != .invalid else { return }
        UIApplication.shared.endBackgroundTask(holding)
        holding = .invalid
    }

    /// 还差多少毫秒的声音没传。
    private var remaining: Int {
        store.mine().filter { $0.ended && !$0.isPending && !$0.blocked && !$0.site && !$0.deleting }.reduce(0) { $0 + $1.saved - $1.uploaded }
    }

    private func askForLongTask() {
        guard carried == nil, remaining > 0 else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: Self.longTask, title: "上传录音", subtitle: "切走也会接着传")
        try? BGTaskScheduler.shared.submit(request)
    }

    private func woken(_ task: BGTask) {
        let handed = Handed(task: task)
        if let long = task as? BGContinuedProcessingTask {
            carried = long
            load = max(1, remaining)
            long.progress.totalUnitCount = Int64(load)
        }
        // 系统要收回时间，或者人在进度条上点了取消：手上这段断了没关系，下次从这段接着来。
        task.expirationHandler = { [weak self] in
            Task { @MainActor in
                self?.carried = nil
                handed.task.setTaskCompleted(success: false)
            }
        }
        Task {
            await uploader.wake()
            if carried === handed.task { carried = nil }
            handed.task.setTaskCompleted(success: true)
            await planNext()
        }
    }

    private func stepped(_ id: String?) {
        sending = id
        // 正开着 App 传的时候别自动锁屏，锁了就传不快了。
        UIApplication.shared.isIdleTimerDisabled = id != nil
        if let carried {
            carried.progress.completedUnitCount = Int64(max(0, load - remaining))
            carried.updateTitle("上传录音", subtitle: "还剩 \(max(1, remaining / 60_000)) 分钟的录音")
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
        let later = BGProcessingTaskRequest(identifier: Self.laterTask)
        later.requiresNetworkConnectivity = true
        later.earliestBeginDate = date
        try? BGTaskScheduler.shared.submit(later)
    }
}
