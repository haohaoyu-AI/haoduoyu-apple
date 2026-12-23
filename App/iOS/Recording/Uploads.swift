import Network
import UIKit

/// 什么时候去传：登录核对好、选好种类、联上网、回到前台、到了该重试的时间。切走以后也尽量传完。
@MainActor
final class Uploads {
    private let uploader: Uploader
    private let monitor = NWPathMonitor()
    private(set) var online = true
    /// 有一条往前走了一步。
    var changed: () -> Void = {}
    private var timer: Task<Void, Never>?
    private var holding = UIBackgroundTaskIdentifier.invalid

    init(store: TakeStore, cookie: @escaping @Sendable () async -> String?) {
        let relay = Relay()
        uploader = Uploader(store: store, site: SiteClient(origin: Site.origin.absoluteString), cookie: cookie) {
            Task { @MainActor in relay.uploads?.changed() }
        }
        relay.uploads = self
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in relay.uploads?.networkChanged(online) }
        }
        monitor.start(queue: .main)
    }

    /// 上传那边不认得这个类，隔着它传话。
    @MainActor private final class Relay { weak var uploads: Uploads? }

    private func networkChanged(_ now: Bool) {
        let back = now && !online
        online = now
        changed()
        if back { go() }
    }

    func signedIn() { work { await $0.signedIn() } }

    func go(byHand: Bool = false) { work { await $0.wake() } }

    private func work(_ job: @escaping @Sendable (Uploader) async -> Void) {
        timer?.cancel()
        hold()
        Task {
            await job(uploader)
            letGo()
            await setTimer()
            changed()
        }
    }

    /// 刚好切走时，向系统多要一会儿时间，把手上这段传完。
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

    private func setTimer() async {
        guard let next = await uploader.nextTime() else { return }
        let wait = max(1, Double(next) / 1000 - Date.now.timeIntervalSince1970)
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { self?.go() }
        }
    }
}
