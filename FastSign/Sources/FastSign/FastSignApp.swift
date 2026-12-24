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
                // UIKit pieces (the refresh spinner, Files, menus) take the window's style, not SwiftUI's: without
                // this, Dark on a Light iPhone draws a dark spinner on the dark page.
                .onChange(of: model.prefs.appearance, initial: true) { _, appearance in
                    let style: UIUserInterfaceStyle = switch appearance { case .dark: .dark; case .light: .light; case .system: .unspecified }
                    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                        for window in scene.windows { window.overrideUserInterfaceStyle = style }
                    }
                }
                .tint(.primary)
                // No scroll bars anywhere: every page is short enough to read at a glance, and the bar is noise.
                .scrollIndicators(.never)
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
        BackgroundRefresh.register()
        #if DEBUG
        DownloadTest.startIfAsked()
        #endif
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
