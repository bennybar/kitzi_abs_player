import SwiftUI
import UserNotifications

@main
struct KitziApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Countly.shared.start()
        BackgroundTasks.register()
        UNUserNotificationCenter.current().delegate = self
        #if DEBUG
        // Test hook: sign in from the environment (simulator runs only).
        let env = ProcessInfo.processInfo.environment
        if let server = env["KITZI_TEST_SERVER"], let user = env["KITZI_TEST_USER"], let pass = env["KITZI_TEST_PASS"],
           !Session.shared.signedIn || Session.shared.baseURL != server {
            Task { _ = await API.shared.login(base: server, username: user, password: pass) }
        }
        if let url = env["KITZI_ACHEW_URL"] {
            Task {
                if url == "clear" {
                    Achew.shared.clear()
                    AppSettings.shared.achewEnabled = false
                } else {
                    try? await Achew.shared.connect(url: url, username: env["KITZI_ACHEW_USER"] ?? "", password: env["KITZI_ACHEW_PASS"] ?? "")
                    AppSettings.shared.achewEnabled = true
                }
            }
        }
        if let url = env["KITZI_SHELFARR_URL"], let token = env["KITZI_SHELFARR_TOKEN"] {
            Task {
                try? await Shelfarr.shared.connect(url: url, token: token, username: env["KITZI_SHELFARR_USER"] ?? "", password: env["KITZI_SHELFARR_PASS"] ?? "")
                AppSettings.shared.showShelfarrTab = true
            }
        }
        #endif
        _ = Downloads.shared
        _ = Player.shared
        PhoneLink.shared.start()
        #if DEBUG
        Task { await PhoneLink.shared.runDebugHooks() }
        #endif
        return true
    }

    // Shown while the app is open too.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    /// Tapped: open what it's about. The completion handler on the main thread:
    /// the async form of this method finished on a background thread, which UIKit
    /// asserts against (the app crashed on every tap).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        var plain: [String: String] = [:]
        for (k, v) in info { if let k = k as? String, let v = v as? String { plain[k] = v } }
        // (UIKit's handler isn't Sendable; it's only called once, on the main thread.)
        nonisolated(unsafe) let done = completionHandler
        DispatchQueue.main.async {
            MainActor.assumeIsolated { NotificationRoute.shared.handle(plain) }
            done()
        }
    }

    /// iOS relaunched us for finished background downloads.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Downloads.sessionId else { completionHandler(); return }
        Downloads.shared.backgroundCompletion = completionHandler
    }
}
