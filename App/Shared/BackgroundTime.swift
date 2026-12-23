#if os(iOS)
import UIKit

/// 切走以后向系统多要的几十秒，办完手上的事就还。系统到点会来催，那时必须马上还，不然整个 App 会被关掉。
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.giveBack() }
        }
    }

    func giveBack() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
