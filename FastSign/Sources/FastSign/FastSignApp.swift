import CoreSpotlight
import SwiftUI
import UserNotifications

@main
struct FastSignApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        LaunchTiming.begin()
        Mono.registerFonts()
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(model.prefs.appearance.scheme)
                .tint(.primary)
                // No scroll bars anywhere: every page is short enough to read at a glance, and the bar is noise.
                .scrollIndicators(.hidden)
                .onOpenURL { url in model.handle(url: url) }
                .onContinueUserActivity(CSSearchableItemActionType) { model.openFromSpotlight($0) }
        }
    }
}

/// Background downloads (iOS relaunches FastSign when a transfer ends) and taps on FastSign's notifications.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BackgroundDownloads.shared.orphanFinished = { title in
            // FastSign was closed mid-download; the file waits in Caches for the next Get of the same app.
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
