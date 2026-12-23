import UIKit
import UserNotifications

/// SwiftUI 自己管不到的两件事：长按图标的快捷入口，和点通知。
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        // App 没开着时从图标快捷入口进来。
        if let item = options.shortcutItem { SceneDelegate.open(item) }
        return configuration
    }

    /// App 开着时，录音提醒不用弹；专注到点网页自己会写，手机只出一声。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done(notification.request.identifier == TodaySurface.alarm ? [.sound] : [])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        if response.notification.request.identifier == TodaySurface.alarm { Task { @MainActor in PhoneApp.shared.go(.focus) } }
        done()
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    static func open(_ item: UIApplicationShortcutItem) {
        if let route = Route(rawValue: item.type) { PhoneApp.shared.go(route) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem, completionHandler done: @escaping (Bool) -> Void) {
        Self.open(item)
        done(true)
    }
}
