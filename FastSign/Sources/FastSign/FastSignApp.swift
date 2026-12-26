import CoreSpotlight
import SwiftUI
import UserNotifications

@main
struct FastSignApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var model: AppModel

    init() {
        LaunchTiming.begin()
        LaunchTiming.watchForStalls()
        Mono.registerFonts()
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(model.prefs.appearance.scheme)
                // UIKit things like the spinner follow the window, not SwiftUI. Without this, Dark
                // on a light iPhone gets you a dark spinner on a dark page.
                .onChange(of: model.prefs.appearance, initial: true) { _, appearance in
                    let style: UIUserInterfaceStyle = switch appearance { case .dark: .dark; case .light: .light; case .system: .unspecified }
                    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                        for window in scene.windows { window.overrideUserInterfaceStyle = style }
                    }
                }
                .tint(.primary)
                // No scroll bars, they're just noise.
                .scrollIndicators(.never)
                .onOpenURL { url in model.handle(url: url) }
                .onContinueUserActivity(CSSearchableItemActionType) { model.openFromSpotlight($0) }
        }
    }
}

/// Finished background downloads, and taps on our notifications.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BackgroundRefresh.register()
        #if DEBUG
        DownloadTest.startIfAsked()
        #endif
        BackgroundDownloads.shared.orphanFinished = { title in
            // FastSign got closed while downloading. The file waits in Caches until the next Get.
            Notify.post(title.isEmpty ? "Download finished" : "\(title) downloaded", "Tap Get in FastSign to install.")
        }
        BackgroundDownloads.shared.reconnect()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundDownloads.shared.handleEvents(identifier, completion: completionHandler)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in Notify.opened?() }
        completionHandler()
    }

    /// Never shown over FastSign itself: the install screen already says it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([])
    }
}
